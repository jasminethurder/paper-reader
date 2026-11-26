import SwiftUI
import PaperCore

enum InspectorTab: String, CaseIterable, Identifiable {
    case summary, chat, notes, annotations, info
    var id: String { rawValue }
    var label: String {
        switch self {
        case .summary: return "精读"
        case .chat: return "对话"
        case .notes: return "笔记"
        case .annotations: return "标注"
        case .info: return "信息"
        }
    }
    var symbol: String {
        switch self {
        case .summary: return "sparkles"
        case .chat: return "bubble.left.and.text.bubble.right"
        case .notes: return "note.text"
        case .annotations: return "highlighter"
        case .info: return "info.circle"
        }
    }
}

/// 划词翻译 / 解释
@Observable
@MainActor
final class SelectionAssist {
    var text = ""
    var mode: SelectionAction = .translate
    var result = ""
    var running = false
    var visible = false
    @ObservationIgnored private var task: Task<Void, Never>?

    func run(_ action: SelectionAction, text: String, ctx: PaperContext, model: String?) {
        task?.cancel()
        self.text = text
        mode = action
        result = ""
        running = true
        visible = true
        let prompt: String
        if case .explain = action { prompt = Prompts.explainSelection(text, ctx: ctx) } else { prompt = Prompts.translateSelection(text, ctx: ctx) }
        task = Task { [weak self] in
            var opts = CodexThreadOptions(model: model, baseInstructions: Prompts.selectionBase, lean: true)
            opts.reasoningSummary = "none"
            let throttle = Throttle(interval: 0.05)
            do {
                let r = try await CodexService.shared.complete(prompt, options: opts, effort: "low", timeout: 300) { ev in
                    if case .text(let t) = ev, throttle.ready() { Task { @MainActor in self?.result = t } }
                }
                self?.result = r.text
            } catch {
                if !(error is CancellationError) { self?.result = "⚠️ " + error.localizedDescription }
            }
            self?.running = false
        }
    }

    func close() {
        task?.cancel()
        visible = false
    }
}

/// 阅读区用到的文件状态。只在文件变化时读取一次磁盘，而不是每次界面刷新都去 stat 文件
struct PaperFileStamps: Equatable {
    var originalExists = false
    var translatedExists = false
    var bilingualExists = false
    /// 文件身份 + 大小 + 修改时间 + 补充材料，变化时重新加载 PDF
    var originalToken = ""
    var translatedToken = ""

    static func read(_ files: PaperFiles, supplements: [URL]) -> PaperFileStamps {
        let fm = FileManager.default
        let supplementsToken = supplements.map(\.lastPathComponent).joined(separator: "/")
        func token(_ url: URL) -> String {
            let a = try? fm.attributesOfItem(atPath: url.path)
            let number = (a?[.systemFileNumber] as? NSNumber)?.uint64Value ?? 0
            let size = (a?[.size] as? NSNumber)?.uint64Value ?? 0
            let modified = (a?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
            return "\(number)/\(size)/\(modified)/\(supplementsToken)"
        }
        var s = PaperFileStamps()
        s.originalExists = fm.fileExists(atPath: files.originalPDF.path)
        s.translatedExists = fm.fileExists(atPath: files.translatedPDF.path)
        s.bilingualExists = fm.fileExists(atPath: files.bilingual.path)
        if s.originalExists { s.originalToken = token(files.originalPDF) }
        if s.translatedExists { s.translatedToken = token(files.translatedPDF) }
        return s
    }
}

struct PaperDetailView: View {
    @Environment(AppModel.self) private var model
    let paperId: String
    @Binding var columns: NavigationSplitViewVisibility

    @State private var mode: ReadingMode = .translated
    @State private var tab: InspectorTab = .summary
    @State private var originalCtl = PDFController()
    @State private var translatedCtl = PDFController()
    @State private var assist = SelectionAssist()
    @State private var chatQuote: String?
    @State private var searchText = ""
    @State private var showSearch = false
    @State private var fileToken = UUID().uuidString
    @State private var supplementaryPDFs: [URL] = []
    @State private var lastFocused: String = "original"
    @State private var bilingualJump: BilingualJump?
    @State private var initialized = false
    @State private var stamps = PaperFileStamps()
    @FocusState private var searchFocused: Bool

    var paper: Paper? { model.paper(paperId) }
    var files: PaperFiles { model.files(paperId) }

    var body: some View {
        @Bindable var model = model
        if let paper {
            readerContent(paper)
                .splitGrip(.trailing, width: 8, enabled: model.settings.showInspector)
                .inspector(isPresented: $model.settings.showInspector) {
                    InspectorView(paperId: paperId, tab: $tab, chatQuote: $chatQuote, onJump: jump)
                        .splitGrip(.leading, width: 5)
                        .inspectorColumnWidth(min: 320, ideal: 400, max: 680)
                }
                .toolbar { toolbar(paper) }
                .navigationTitle(paper.displayTitle)
                .onAppear {
                    supplementaryPDFs = files.supplementaryPDFs
                    refreshStamps()
                    setup(paper)
                }
                .onReceive(NotificationCenter.default.publisher(for: .paperFilesChanged)) { n in
                    if (n.object as? String) == paperId {
                        fileToken = UUID().uuidString
                        refreshStamps()
                        if mode == .original, paper.translation.hasPDF, model.settings.defaultReadingMode == .translated { mode = .translated }
                    }
                }
                .onReceive(NotificationCenter.default.publisher(for: .paperSupplementsChanged)) { notification in
                    guard (notification.object as? String) == paperId else { return }
                    supplementaryPDFs = files.supplementaryPDFs
                    refreshStamps()
                    if mode == .bilingual || (mode == .translated && !paper.translation.hasPDF) { mode = .original }
                }
                // 兜底：下载 / 翻译任务结束、译文状态变化时重新检查文件
                .onChange(of: model.isRunning(paperId, .download)) { refreshStamps() }
                .onChange(of: paper.translation.hasPDF) { refreshStamps() }
                .onChange(of: paper.translation.hasBilingual) { refreshStamps() }
                .onDisappear { saveProgress() }
        }
    }

    // MARK: 阅读区

    @ViewBuilder
    func readerContent(_ p: Paper) -> some View {
        ZStack(alignment: .bottomTrailing) {
            Group {
                switch mode {
                case .original:
                    if stamps.originalExists {
                        pdfPane(doc: "original", url: files.originalPDF, token: stamps.originalToken, ctl: originalCtl, paper: p)
                    } else {
                        TranslationStatusView(paperId: paperId, mode: $mode)
                    }
                case .translated:
                    if p.translation.hasPDF && stamps.translatedExists {
                        pdfPane(doc: "translated", url: files.translatedPDF, token: stamps.translatedToken, ctl: translatedCtl, paper: p)
                    } else {
                        TranslationStatusView(paperId: paperId, mode: $mode)
                    }
                case .sideBySide:
                    if p.translation.hasPDF && stamps.originalExists && stamps.translatedExists {
                        let syncScroll = model.settings.syncScroll
                        HSplitView {
                            pdfPane(doc: "original", url: files.originalPDF, token: stamps.originalToken, ctl: originalCtl, paper: p,
                                    scrollPeer: syncScroll ? translatedCtl : nil)
                                .frame(minWidth: 280)
                                .splitGrip(.trailing, width: 8)
                            pdfPane(doc: "translated", url: files.translatedPDF, token: stamps.translatedToken, ctl: translatedCtl, paper: p,
                                    scrollPeer: syncScroll ? originalCtl : nil)
                                .frame(minWidth: 280)
                                .splitGrip(.leading, width: 5)
                        }
                    } else {
                        TranslationStatusView(paperId: paperId, mode: $mode)
                    }
                case .bilingual:
                    if p.translation.hasBilingual && stamps.bilingualExists {
                        BilingualView(paperId: paperId, token: fileToken, jump: bilingualJump,
                                      onAsk: { askAbout($0) },
                                      onTranslate: { handle(.translate, text: $0, page: 0) })
                    } else {
                        TranslationStatusView(paperId: paperId, mode: $mode)
                    }
                }
            }

            if assist.visible {
                SelectionAssistCard(assist: assist,
                                    onAsk: { askAbout(assist.text); assist.close() },
                                    onNote: { appendNote(assist.text, page: nil, extra: assist.result); assist.close() })
                    .padding(16)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        // 切换阅读模式不做淡入淡出：两个 PDF 视图同时存在、叠加渲染会明显卡顿
        .animation(.snappy, value: assist.visible)
    }

    func refreshStamps() {
        let new = PaperFileStamps.read(files, supplements: supplementaryPDFs)
        if new != stamps { stamps = new }
    }

    func pdfPane(doc: String, url: URL, token: String, ctl: PDFController, paper: Paper, scrollPeer: PDFController? = nil) -> some View {
        let store = model.annotationStore(for: paperId, doc: doc)
        return PDFKitView(url: url, reloadToken: token,
                          controller: ctl, store: store, annotationRevision: store.revision,
                          initialPage: paper.lastPage[doc] ?? 0, dark: model.settings.pdfDarkMode,
                          scrollPeer: scrollPeer, supplementaryPDFs: supplementaryPDFs)
            .overlay {
                if ctl.isLoading && ctl.pageCount == 0 {
                    ProgressView().controlSize(.small)
                }
            }
            .overlay(alignment: .bottomLeading) {
                if ctl.pageCount > 0 {
                    Text("\(ctl.pageIndex + 1) / \(ctl.pageCount)")
                        .font(.system(size: 11, weight: .medium).monospacedDigit())
                        .padding(.horizontal, 8).padding(.vertical, 3)
                        .background(.regularMaterial, in: Capsule())
                        .padding(10)
                        .allowsHitTesting(false)
                }
            }
            .onAppear {
                ctl.onAction = { action, text, page in handle(action, text: text, page: page) }
            }
            .simultaneousGesture(TapGesture().onEnded { lastFocused = doc })
    }

    // MARK: 工具栏

    @ToolbarContentBuilder
    func toolbar(_ p: Paper) -> some ToolbarContent {
        ToolbarItem(placement: .navigation) {
            Button {
                withAnimation { columns = columns == .detailOnly ? .all : .detailOnly }
            } label: {
                Label("专注阅读", systemImage: columns == .detailOnly ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
            }
            .help(columns == .detailOnly ? "显示侧边栏与列表" : "专注阅读（隐藏侧边栏与列表）")
        }
        ToolbarItem(placement: .principal) {
            Picker("阅读模式", selection: $mode) {
                ForEach(ReadingMode.allCases) { m in
                    Label(m.label, systemImage: m.symbol).labelStyle(.titleOnly).tag(m).help(m.help)
                }
            }
            .pickerStyle(.segmented)
            .frame(width: 260)
            .help("阅读模式")
        }
        ToolbarItemGroup(placement: .primaryAction) {
            if mode != .bilingual {
                Menu {
                    ForEach(Array(zip(["黄色", "绿色", "蓝色", "粉色", "紫色"], HighlightColor.all)), id: \.1.hex) { name, c in
                        Button { activeController.apply(.highlight(c.hex)) } label: { Label(name, systemImage: "circle.fill") }
                    }
                    Divider()
                    Button("下划线") { activeController.apply(.underline("#E5609B")) }
                } label: {
                    Label("高亮", systemImage: "highlighter")
                } primaryAction: {
                    activeController.apply(.highlight(HighlightColor.yellow.hex))
                }
                .help("高亮选中的文字（右键可选择更多操作）")
                .keyboardShortcut("h", modifiers: [.command, .shift])

                Button { assistSelection(.translate) } label: { Label("划词翻译", systemImage: "character.bubble") }
                    .help("翻译选中的文字（⌘⇧Y）")
                    .keyboardShortcut("y", modifiers: [.command, .shift])

                if showSearch {
                    searchBar
                }
                // 查找按钮一直存在，⌘F 随时可用（以前打开查找栏后按钮消失，⌘F 就失效了）
                Button {
                    showSearch = true
                    searchFocused = true
                } label: { Label("查找", systemImage: "magnifyingglass") }
                    .keyboardShortcut("f", modifiers: .command)
                    .help("在 PDF 中查找（⌘F，⌘G 下一个，⇧⌘G 上一个，Esc 关闭）")

                Menu {
                    Button("放大") { activeController.zoomIn() }.keyboardShortcut("+", modifiers: .command)
                    Button("缩小") { activeController.zoomOut() }.keyboardShortcut("-", modifiers: .command)
                    Button("适合宽度") { activeController.fitWidth() }.keyboardShortcut("0", modifiers: .command)
                    Divider()
                    Toggle("夜间模式（反色）", isOn: Binding(get: { model.settings.pdfDarkMode }, set: { model.settings.pdfDarkMode = $0 }))
                    if mode == .sideBySide {
                        Toggle("同步滚动", isOn: Binding(get: { model.settings.syncScroll }, set: { model.settings.syncScroll = $0 }))
                    }
                } label: {
                    Label("显示", systemImage: "textformat.size")
                }
                .help("缩放与显示")
            }

            translateButton(p)

            Button {
                withAnimation(.snappy) { model.settings.showInspector.toggle() }
            } label: {
                Label("侧边面板", systemImage: "sidebar.right")
            }
            .help("显示/隐藏 AI 面板（⌘⌥I）")
            .keyboardShortcut("i", modifiers: [.command, .option])
        }
    }

    @ViewBuilder
    func translateButton(_ p: Paper) -> some View {
        if let job = model.job(paperId, .translate) {
            Button { model.cancelJob(paperId, .translate) } label: {
                HStack(spacing: 6) {
                    if job.progress >= 0 {
                        ProgressView(value: job.progress).progressViewStyle(.circular).controlSize(.small)
                    } else {
                        ProgressView().controlSize(.small)
                    }
                    Text(job.progress >= 0 ? "\(Int(job.progress * 100))%" : "处理中").monospacedDigit()
                }
            }
            .help("\(job.stage)\(job.detail.map { " · " + $0 } ?? "")（点击取消）")
        } else if model.job(paperId, .download) != nil {
            ProgressView().controlSize(.small).help("正在下载")
        } else {
            Menu {
                Button("翻译（继续未完成的部分）") { model.translate(paperId) }
                Button("全部重新翻译") { model.translate(paperId, fresh: true) }
                if p.hasSource && p.translation.status == .done {
                    Divider()
                    Button("仅重新编译中文 PDF") { model.recompile(paperId) }
                    Button("让 Codex 修复编译错误") { model.aiFixCompile(paperId) }
                }
            } label: {
                Label(p.translation.status == .done ? "已翻译" : "翻译", systemImage: p.translation.status == .done ? "checkmark.seal" : "character.book.closed.zh")
            } primaryAction: {
                if p.translation.status == .done { mode = p.translation.hasPDF ? .translated : .bilingual } else { model.translate(paperId) }
            }
            .help(p.translation.status == .done ? "已翻译（点击查看，右侧箭头可重新翻译）" : "翻译为中文（⌘⇧T）")
        }
    }

    /// 查找栏：结果计数、上一个/下一个、Esc 关闭
    @ViewBuilder
    var searchBar: some View {
        let ctl = activeController
        HStack(spacing: 4) {
            TextField("在 PDF 中查找", text: $searchText)
                .textFieldStyle(.roundedBorder)
                .frame(width: 160)
                .focused($searchFocused)
                .onSubmit {
                    if ctl.searchText == searchText && !ctl.searchResults.isEmpty { ctl.nextResult(1) } else { ctl.search(searchText) }
                }
                .onExitCommand { closeSearch() }
            Group {
                if ctl.searching && ctl.searchResults.isEmpty {
                    ProgressView().controlSize(.mini)
                } else if !ctl.searchText.isEmpty {
                    Text(ctl.searchResults.isEmpty ? "无结果" : "\(ctl.searchIndex + 1)/\(ctl.searchResults.count)\(ctl.searching ? "+" : "")")
                        .font(.system(size: 11).monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
            .frame(minWidth: 44)
            Button { ctl.nextResult(-1) } label: { Image(systemName: "chevron.up") }
                .keyboardShortcut("g", modifiers: [.command, .shift])
                .disabled(ctl.searchResults.isEmpty)
                .help("上一个（⇧⌘G）")
            Button { ctl.nextResult(1) } label: { Image(systemName: "chevron.down") }
                .keyboardShortcut("g", modifiers: .command)
                .disabled(ctl.searchResults.isEmpty)
                .help("下一个（⌘G）")
            Button { closeSearch() } label: { Image(systemName: "xmark.circle.fill") }
                .buttonStyle(.borderless)
                .foregroundStyle(.secondary)
                .help("关闭查找（Esc）")
        }
    }

    func closeSearch() {
        originalCtl.clearSearch()
        translatedCtl.clearSearch()
        searchText = ""
        showSearch = false
        searchFocused = false
    }

    var activeController: PDFController {
        switch mode {
        case .original: return originalCtl
        case .translated: return translatedCtl
        default:
            if !translatedCtl.selectedText.isEmpty { return translatedCtl }
            if !originalCtl.selectedText.isEmpty { return originalCtl }
            return lastFocused == "translated" ? translatedCtl : originalCtl
        }
    }

    // MARK: 行为

    func setup(_ p: Paper) {
        guard !initialized else { return }
        initialized = true
        let pref = model.settings.defaultReadingMode
        if (pref == .translated || pref == .sideBySide) && !p.translation.hasPDF {
            mode = p.translation.hasBilingual ? .bilingual : .original
        } else if pref == .bilingual && !p.translation.hasBilingual {
            mode = .original
        } else {
            mode = pref
        }
        if p.translation.status != .done && model.job(paperId, .translate) != nil { mode = .translated }
    }

    func saveProgress() {
        model.update(paperId) { p in
            if let position = originalCtl.scrollPosition { p.lastPage["original"] = position.page }
            if let position = translatedCtl.scrollPosition { p.lastPage["translated"] = position.page }
        }
    }

    func handle(_ action: SelectionAction, text: String, page: Int) {
        switch action {
        case .translate, .explain:
            guard let p = paper else { return }
            assist.run(action, text: text, ctx: model.paperContext(p), model: model.settings.chatModel.isEmpty ? nil : model.settings.chatModel)
        case .ask:
            askAbout(text)
        case .note:
            appendNote(text, page: page, extra: nil)
        default:
            break
        }
    }

    func assistSelection(_ action: SelectionAction) {
        let text = activeController.selectedText
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            model.toast("请先在 PDF 中选中文字")
            return
        }
        handle(action, text: PDFController.clean(text), page: activeController.pageIndex)
    }

    func askAbout(_ text: String) {
        chatQuote = text
        tab = .chat
        if !model.settings.showInspector { withAnimation { model.settings.showInspector = true } }
    }

    func appendNote(_ text: String, page: Int?, extra: String?) {
        let url = files.notes
        var notes = TextFile.read(url) ?? ""
        if !notes.isEmpty && !notes.hasSuffix("\n\n") { notes += notes.hasSuffix("\n") ? "\n" : "\n\n" }
        notes += "> " + text.replacingOccurrences(of: "\n", with: "\n> ")
        if let page { notes += "\n> —— 第 \(page + 1) 页" }
        notes += "\n\n"
        if let extra, !extra.isEmpty { notes += extra + "\n\n" }
        try? TextFile.write(notes, to: url)
        NotificationCenter.default.post(name: .notesChanged, object: paperId)
        model.toast("已加入笔记")
    }

    func jump(_ doc: String, _ a: PaperAnnotation) {
        if doc == "bilingual" {
            if mode != .bilingual { mode = .bilingual }
            bilingualJump = BilingualJump(key: a.anchor ?? "", hid: a.id)
            return
        }
        let page = a.page
        let rect = a.rects.first.map { CGRect(x: $0.x, y: $0.y, width: $0.w, height: $0.h) }
        if doc == "translated" {
            if mode != .translated && mode != .sideBySide { mode = .translated }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                if let rect { translatedCtl.go(to: page, rect: rect) } else { translatedCtl.go(to: page) }
            }
        } else {
            if mode != .original && mode != .sideBySide { mode = .original }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                if let rect { originalCtl.go(to: page, rect: rect) } else { originalCtl.go(to: page) }
            }
        }
    }
}

extension Notification.Name {
    static let notesChanged = Notification.Name("PaperReader.notesChanged")
}

extension Optional where Wrapped == String {
    var orEmpty: String { self ?? "" }
}

// MARK: - 翻译状态页

struct TranslationStatusView: View {
    @Environment(AppModel.self) private var model
    let paperId: String
    @Binding var mode: ReadingMode

    var body: some View {
        let p = model.paper(paperId)
        VStack(spacing: 18) {
            if let job = model.job(paperId, .download) {
                progressCard(icon: "arrow.down.circle", title: "正在下载论文", job: job, cancel: { model.cancelJob(paperId, .download) })
            } else if let job = model.job(paperId, .translate) {
                progressCard(icon: "character.book.closed.zh", title: "正在翻译", job: job, cancel: { model.cancelJob(paperId, .translate) })
                if p?.translation.hasBilingual == false {
                    Text("翻译完成后会自动编译成中文 PDF。你可以先切换到「原文」阅读，或在右侧让 AI 先做精读总结。")
                        .font(.system(size: 12)).foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 420)
                }
            } else if let p {
                VStack(spacing: 14) {
                    Image(systemName: p.translation.status == .failed ? "exclamationmark.triangle" : "character.book.closed.zh")
                        .font(.system(size: 40, weight: .light))
                        .foregroundStyle(p.translation.status == .failed ? .orange : Palette.accent)
                    Text(headline(p)).font(.title3.weight(.semibold))
                    if let e = p.translation.error {
                        Text(e).font(.system(size: 12)).foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 460).textSelection(.enabled)
                    }
                    Text(p.hasSource ? "将翻译 LaTeX 源码并重新编译，保留原论文的版式、公式和图表。" : "这篇论文没有 LaTeX 源码，将生成逐段双语对照。")
                        .font(.system(size: 12)).foregroundStyle(.secondary)
                    HStack {
                        Button {
                            model.translate(paperId)
                        } label: {
                            Label(p.translation.status == .none ? "开始翻译" : "继续翻译", systemImage: "play.fill").padding(.horizontal, 8)
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.large)
                        if p.translation.hasBilingual {
                            Button("查看双语对照") { mode = .bilingual }.controlSize(.large)
                        }
                        Button("阅读原文") { mode = .original }.controlSize(.large)
                    }
                    if p.translation.status == .failed || (p.translation.status == .done && !p.translation.hasPDF && p.hasSource) {
                        HStack {
                            Button("查看编译日志") { NSWorkspace.shared.open(model.files(paperId).compileLog) }
                            Button("让 Codex 修复编译") { model.aiFixCompile(paperId) }
                        }
                        .controlSize(.small)
                    }
                }
            }
        }
        .padding(30)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.background)
    }

    func headline(_ p: Paper) -> String {
        switch p.translation.status {
        case .none: return "还没有中文版本"
        case .failed: return "翻译未完成"
        case .cancelled: return "翻译已暂停"
        case .done: return p.translation.hasPDF ? "已翻译" : "已生成双语对照，但中文 PDF 编译失败"
        case .running: return "等待翻译"
        }
    }

    func progressCard(icon: String, title: String, job: JobState, cancel: @escaping () -> Void) -> some View {
        VStack(spacing: 14) {
            Image(systemName: icon).font(.system(size: 36, weight: .light)).foregroundStyle(Palette.accent)
                .symbolEffect(.pulse, options: .repeating)
            Text(title).font(.title3.weight(.semibold))
            VStack(spacing: 6) {
                if job.progress >= 0 {
                    ProgressView(value: job.progress).frame(width: 320)
                } else {
                    ProgressView().progressViewStyle(.linear).frame(width: 320)
                }
                HStack {
                    Text(job.stage).font(.system(size: 12)).foregroundStyle(.secondary)
                    Spacer()
                    if let d = job.detail { Text(d).font(.system(size: 12).monospacedDigit()).foregroundStyle(.secondary) }
                }
                .frame(width: 320)
                TimelineView(.periodic(from: .now, by: 1)) { _ in
                    Text("已用时 \(Self.elapsed(job.startedAt))").font(.system(size: 11).monospacedDigit()).foregroundStyle(.tertiary)
                }
            }
            Button("取消", action: cancel).controlSize(.small)
        }
    }

    static func elapsed(_ d: Date) -> String {
        let s = Int(Date().timeIntervalSince(d))
        return s < 60 ? "\(s) 秒" : "\(s / 60) 分 \(s % 60) 秒"
    }
}

// MARK: - 划词浮窗

struct SelectionAssistCard: View {
    @Bindable var assist: SelectionAssist
    var onAsk: () -> Void
    var onNote: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label(isExplain ? "解释" : "翻译", systemImage: isExplain ? "lightbulb" : "character.bubble")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(Palette.accent)
                if assist.running { ProgressView().controlSize(.mini) }
                Spacer()
                Button { assist.close() } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                    .buttonStyle(.borderless)
                    .keyboardShortcut(.cancelAction)
            }
            Text(assist.text).font(.system(size: 11.5)).foregroundStyle(.secondary).lineLimit(3)
            Divider()
            ScrollView {
                Text(LocalizedStringKey(assist.result.isEmpty ? "…" : assist.result))
                    .font(.system(size: 13.5))
                    .lineSpacing(3)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 260)
            HStack {
                Button("复制") { copyToPasteboard(assist.result) }.disabled(assist.result.isEmpty)
                Button("加入笔记", action: onNote).disabled(assist.result.isEmpty)
                Spacer()
                Button("继续追问", action: onAsk)
            }
            .controlSize(.small)
        }
        .padding(14)
        .frame(width: 400)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(.separator.opacity(0.6), lineWidth: 0.5))
        .shadow(color: .black.opacity(0.18), radius: 20, y: 8)
    }

    var isExplain: Bool { if case .explain = assist.mode { return true }; return false }
}
