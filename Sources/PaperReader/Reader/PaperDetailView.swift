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
    /// 在独立窗口中打开（没有侧边栏和列表）
    var standalone = false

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
    /// 划词浮窗属于哪个 PDF（"original" / "translated"），nil 表示放在右下角
    @State private var assistDoc: String?
    @State private var showGoToPage = false
    /// “网页 / 网页翻译”模式共用的网页（切换模式不重新加载）
    @State private var livePage = LivePageHolder()
    @AppStorage("reader.navTab") private var navTab = "outline"

    var paper: Paper? { model.paper(paperId) }
    var files: PaperFiles { model.files(paperId) }

    var body: some View {
        @Bindable var model = model
        if let paper {
            HStack(spacing: 0) {
                if showsNavPanel(paper) {
                    PDFNavPanel(controller: activeController, tab: $navTab)
                        .frame(width: 220)
                        .transition(.move(edge: .leading))
                    Divider()
                }
                readerContent(paper)
            }
                .splitGrip(.trailing, width: 8, enabled: model.settings.showInspector)
                .inspector(isPresented: $model.settings.showInspector) {
                    InspectorView(paperId: paperId, tab: $tab, chatQuote: $chatQuote, onJump: jump, onJumpToPage: jumpToPage)
                        .splitGrip(.leading, width: 5)
                        .inspectorColumnWidth(min: 320, ideal: 400, max: 680)
                }
                .toolbar { toolbar(paper) }
                .navigationTitle(paper.displayTitle)
                .onAppear {
                    supplementaryPDFs = files.supplementaryPDFs
                    refreshStamps()
                    setup(paper)
                    #if DEMO
                    DemoHooks.shared.originalCtl = originalCtl
                    DemoHooks.shared.translatedCtl = translatedCtl
                    #endif
                }
                #if DEMO
                .onChange(of: DemoHooks.shared.modeTick) { _, _ in if let m = DemoHooks.shared.readingMode { mode = m } }
                #endif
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
                .onChange(of: mode) { old, new in
                    if !new.isPDF || assistDoc != nil { originalCtl.clearAssistAnchor(); translatedCtl.clearAssistAnchor(); assistDoc = nil }
                    showGoToPage = false
                    if old.isWeb && !new.isWeb { saveWebPosition() }
                }
                .onChange(of: assist.visible) { _, visible in
                    if !visible { originalCtl.clearAssistAnchor(); translatedCtl.clearAssistAnchor() }
                }
                .onChange(of: model.settings.clickToLocate) { _, on in originalCtl.clickToLocate = on; translatedCtl.clickToLocate = on }
                // 定时保存阅读位置（以前只在离开时保存，崩溃或强制退出会丢失）
                .task(id: paperId) {
                    while !Task.isCancelled {
                        try? await Task.sleep(nanoseconds: 20_000_000_000)
                        if Task.isCancelled { break }
                        saveProgress()
                    }
                }
                // 对照模式：后台计算段落对齐
                .task(id: alignmentKey(paper)) { await computeAlignment(paper) }
                .onReceive(NotificationCenter.default.publisher(for: .saveReaderState)) { _ in saveProgress(); saveWebPosition() }
                .focusedSceneValue(\.readerActions, readerActions)
                .onDisappear { saveProgress(); saveWebPosition() }
        }
    }

    /// 这篇论文可以用的阅读模式（网页导入的论文多“网页”“网页翻译”）
    var availableModes: [ReadingMode] {
        guard let p = paper, p.sourceKind == .webPage, p.sourceURL != nil else { return ReadingMode.standard }
        return ReadingMode.forWebPapers
    }

    /// 记下网页模式的滚动位置，下次打开时回到这里
    func saveWebPosition() {
        guard let page = livePage.current else { return }
        let pid = paperId
        Task {
            guard let f = await page.scrollFraction() else { return }
            model.update(pid) { $0.readingPosition["web"] = (f * 1000).rounded() / 1000 }
        }
    }

    func showsNavPanel(_ p: Paper) -> Bool {
        guard model.settings.showPDFNav else { return false }
        switch mode {
        case .original: return stamps.originalExists
        case .translated: return p.translation.hasPDF && stamps.translatedExists
        case .sideBySide: return p.translation.hasPDF && stamps.originalExists && stamps.translatedExists
        case .bilingual, .web, .webTranslated: return false
        }
    }

    var isPDFMode: Bool {
        guard let p = paper else { return false }
        switch mode {
        case .original: return stamps.originalExists
        case .translated: return p.translation.hasPDF && stamps.translatedExists
        case .sideBySide: return p.translation.hasPDF && stamps.originalExists && stamps.translatedExists
        case .bilingual, .web, .webTranslated: return false
        }
    }

    /// 菜单栏“阅读”菜单用到的操作（跟随当前窗口）
    var readerActions: ReaderActions {
        let ctl = activeController
        return ReaderActions(
            paperId: paperId, mode: mode, modes: availableModes, isPDF: isPDFMode,
            canGoBack: isPDFMode && ctl.canGoBack, canGoForward: isPDFMode && ctl.canGoForward,
            navVisible: model.settings.showPDFNav,
            setMode: { m in mode = m },
            goBack: { activeController.goBack() },
            goForward: { activeController.goForward() },
            goToPage: { openGoToPage() },
            toggleNav: { withAnimation(.snappy(duration: 0.2)) { model.settings.showPDFNav.toggle() } }
        )
    }

    func openGoToPage() {
        guard isPDFMode, activeController.pageCount > 0 else { return }
        showGoToPage = true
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
                                    scrollPeer: syncScroll ? translatedCtl : nil, counterpart: translatedCtl)
                                .frame(minWidth: 280)
                                .splitGrip(.trailing, width: 8)
                            pdfPane(doc: "translated", url: files.translatedPDF, token: stamps.translatedToken, ctl: translatedCtl, paper: p,
                                    scrollPeer: syncScroll ? originalCtl : nil, counterpart: originalCtl)
                                .frame(minWidth: 280)
                                .splitGrip(.leading, width: 5)
                        }
                    } else {
                        TranslationStatusView(paperId: paperId, mode: $mode)
                    }
                case .web, .webTranslated:
                    if let s = p.sourceURL, let url = URL(string: s) {
                        WebPageReader(paperId: paperId,
                                      page: livePage.controller(for: url, proxy: model.webProxy, restore: p.readingPosition["web"]),
                                      translated: mode == .webTranslated,
                                      onTranslate: { handle(.translate, text: $0, page: 0) },
                                      onAsk: { askAbout($0) })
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

            if assist.visible && assistDoc == nil {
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

    func pdfPane(doc: String, url: URL, token: String, ctl: PDFController, paper: Paper, scrollPeer: PDFController? = nil, counterpart: PDFController? = nil) -> some View {
        let store = model.annotationStore(for: paperId, doc: doc)
        return PDFKitView(url: url, reloadToken: token,
                          controller: ctl, store: store, annotationRevision: store.revision,
                          initialPosition: Self.savedPosition(paper, doc: doc), dark: model.settings.pdfDarkMode,
                          scrollPeer: scrollPeer, counterpart: counterpart, supplementaryPDFs: supplementaryPDFs)
            .overlay {
                if ctl.isLoading && ctl.pageCount == 0 {
                    ProgressView().controlSize(.small)
                }
            }
            // 页码、浮窗放在单独的子视图里：翻页、滚动时只刷新它们，不会让整个阅读区（工具栏、侧栏、两个 PDF）重新计算
            .overlay(alignment: .bottomLeading) {
                PageIndicator(ctl: ctl, isActive: ctl === activeController, showGoToPage: $showGoToPage) {
                    lastFocused = doc
                    openGoToPage()
                }
            }
            .overlay(alignment: .topLeading) {
                if assist.visible && assistDoc == doc {
                    AssistOverlay(ctl: ctl, assist: assist,
                                  onAsk: { askAbout(assist.text); assist.close() },
                                  onNote: { appendNote(assist.text, page: nil, extra: assist.result); assist.close() })
                }
            }
            .onAppear {
                ctl.onAction = { action, text, page in handle(action, text: text, page: page, from: doc) }
                ctl.onSelectionFinished = { text, page in
                    guard model.settings.translateOnSelect, text.count >= 2, text.count <= 2000 else { return }
                    lastFocused = doc
                    handle(.translate, text: text, page: page, from: doc)
                }
                ctl.clickToLocate = model.settings.clickToLocate
            }
            .simultaneousGesture(TapGesture().onEnded { lastFocused = doc })
    }

    static func savedPosition(_ p: Paper, doc: String) -> PDFScrollPosition {
        if let v = p.readingPosition[doc], v.isFinite, v >= 0 {
            let page = Int(v)
            return PDFScrollPosition(page: page, offset: CGFloat(v - Double(page)))
        }
        return PDFScrollPosition(page: p.lastPage[doc] ?? 0, offset: 0)
    }

    // MARK: 工具栏

    @ToolbarContentBuilder
    func toolbar(_ p: Paper) -> some ToolbarContent {
        ToolbarItemGroup(placement: .navigation) {
            if !standalone {
                Button {
                    withAnimation { columns = columns == .detailOnly ? .all : .detailOnly }
                } label: {
                    Label("专注阅读", systemImage: columns == .detailOnly ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
                }
                .help(columns == .detailOnly ? "显示侧边栏与列表" : "专注阅读（隐藏侧边栏与列表）")
            }
            if mode.isPDF {
                Button {
                    withAnimation(.snappy(duration: 0.2)) { model.settings.showPDFNav.toggle() }
                } label: {
                    Label("目录", systemImage: "sidebar.squares.left")
                }
                .help("目录与缩略图（⌥⌘T）")
            }
        }
        ToolbarItem(placement: .principal) {
            Picker("阅读模式", selection: $mode) {
                ForEach(availableModes) { m in
                    Label(m.label, systemImage: m.symbol).labelStyle(.titleOnly).tag(m).help(m.help)
                }
            }
            .pickerStyle(.segmented)
            .frame(width: availableModes.count > 4 ? 400 : 260)
            .help("阅读模式")
        }
        ToolbarItemGroup(placement: .primaryAction) {
            if mode.isPDF {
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
                    Toggle("选中文字后自动翻译", isOn: Binding(get: { model.settings.translateOnSelect }, set: { model.settings.translateOnSelect = $0 }))
                    if mode == .sideBySide {
                        Divider()
                        Toggle("同步滚动", isOn: Binding(get: { model.settings.syncScroll }, set: { model.settings.syncScroll = $0 }))
                        Toggle("点击段落定位另一侧", isOn: Binding(get: { model.settings.clickToLocate }, set: { model.settings.clickToLocate = $0 }))
                        Text(originalCtl.alignedAnchors > 0 ? "已按段落对齐（\(originalCtl.alignedAnchors) 处锚点）" : "按页码比例对齐")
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
        } else if let pos = model.queuePosition(paperId) {
            Menu {
                Button("立即开始") { model.startQueuedNow(paperId) }
                Button("取消排队") { model.dequeue(paperId) }
            } label: {
                Label("排队中 #\(pos)", systemImage: "hourglass")
            }
            .help("翻译排队中（第 \(pos) 位）")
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
        let original = originalCtl.scrollPosition, translated = translatedCtl.scrollPosition
        // 进度取当前模式下正在看的那份 PDF，且只在用户亲自翻动过之后才更新
        // （只是打开论文、恢复位置时不改，否则会被覆盖成 0；双语视图的进度由 BilingualView 自己保存）
        let progress: Double? = {
            switch mode {
            case .translated: return translatedCtl.userMoved ? translatedCtl.progress : nil
            case .original: return originalCtl.userMoved ? originalCtl.progress : nil
            case .sideBySide: return originalCtl.userMoved || translatedCtl.userMoved ? originalCtl.progress : nil
            case .bilingual, .web, .webTranslated: return nil
            }
        }()
        model.update(paperId) { p in
            if let position = original {
                p.lastPage["original"] = position.page
                p.readingPosition["original"] = Self.encode(position)
            }
            if let position = translated {
                p.lastPage["translated"] = position.page
                p.readingPosition["translated"] = Self.encode(position)
            }
            if let progress { p.readProgress = (progress * 1000).rounded() / 1000 }
        }
    }

    static func encode(_ position: PDFScrollPosition) -> Double {
        Double(position.page) + (Double(position.offset) * 1000).rounded() / 1000
    }

    // MARK: 对照模式的段落对齐

    func alignmentKey(_ p: Paper) -> String {
        // LaTeX 翻译和网页导入的论文都有分段文件，可以按段落对齐
        mode == .sideBySide && p.translation.hasPDF ? "\(stamps.originalToken)|\(stamps.translatedToken)" : ""
    }

    func computeAlignment(_ p: Paper) async {
        let key = alignmentKey(p)
        guard !key.isEmpty else { return }
        let files = files
        let alignment = await PDFAlignmentCache.shared.alignment(key: paperId + "|" + key, files: files)
        guard !Task.isCancelled, let alignment else { return }
        originalCtl.alignment = alignment
        originalCtl.alignmentSide = .a
        translatedCtl.alignment = alignment
        translatedCtl.alignmentSide = .b
        originalCtl.alignedAnchors = alignment.anchors.count
        // 以最近操作的一侧为准，重新对齐另一侧
        if originalCtl.lastReadingUse >= translatedCtl.lastReadingUse { originalCtl.coordinator?.realign() } else { translatedCtl.coordinator?.realign() }
    }

    func handle(_ action: SelectionAction, text: String, page: Int, from doc: String? = nil) {
        switch action {
        case .translate, .explain:
            guard let p = paper else { return }
            // 浮窗跟随选中的文字；双语视图里放在右下角
            if let doc, mode.isPDF {
                let ctl = doc == "translated" ? translatedCtl : originalCtl
                (doc == "translated" ? originalCtl : translatedCtl).clearAssistAnchor()
                ctl.captureAssistAnchor()
                assistDoc = ctl.assistAnchor == nil ? nil : doc
            } else {
                assistDoc = nil
            }
            assist.run(action, text: text, ctx: model.paperContext(p), model: model.settings.chatModel.isEmpty ? nil : model.settings.chatModel)
        case .ask:
            askAbout(text)
        case .note:
            appendNote(text, page: page, extra: nil, doc: doc)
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
        let ctl = activeController
        handle(action, text: PDFController.clean(text), page: ctl.pageIndex, from: ctl === translatedCtl ? "translated" : "original")
    }

    func askAbout(_ text: String) {
        chatQuote = text
        tab = .chat
        if !model.settings.showInspector { withAnimation { model.settings.showInspector = true } }
    }

    /// - Parameter doc: 摘录来自哪份 PDF（决定笔记里“第 N 页”链接跳到哪里）
    func appendNote(_ text: String, page: Int?, extra: String?, doc: String? = nil) {
        let url = files.notes
        var notes = TextFile.read(url) ?? ""
        if !notes.isEmpty && !notes.hasSuffix("\n\n") { notes += notes.hasSuffix("\n") ? "\n" : "\n\n" }
        notes += "> " + text.replacingOccurrences(of: "\n", with: "\n> ")
        if let page {
            let source = doc ?? (activeController === translatedCtl ? "translated" : "original")
            notes += "\n> —— " + NoteLinks.pageLabel(page: page + 1, doc: source)
        }
        notes += "\n\n"
        if let extra, !extra.isEmpty { notes += extra + "\n\n" }
        try? TextFile.write(notes, to: url)
        NotificationCenter.default.post(name: .notesChanged, object: paperId)
        model.toast("已加入笔记")
    }

    /// 笔记里点击“第 N 页”
    func jumpToPage(_ doc: String, _ page: Int) {
        // 视图还没准备好时（刚切换模式、文档还在解析），等文档装好后再跳，而不是靠固定延时
        if doc == "translated", paper?.translation.hasPDF == true {
            if mode != .translated && mode != .sideBySide { mode = .translated }
            translatedCtl.requestJump(page: page)
        } else {
            if mode != .original && mode != .sideBySide { mode = .original }
            originalCtl.requestJump(page: page)
        }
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
            translatedCtl.requestJump(page: page, rect: rect)
        } else {
            if mode != .original && mode != .sideBySide { mode = .original }
            originalCtl.requestJump(page: page, rect: rect)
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
            } else if let pos = model.queuePosition(paperId) {
                VStack(spacing: 14) {
                    Image(systemName: "hourglass").font(.system(size: 36, weight: .light)).foregroundStyle(Palette.accent)
                    Text("排队等待翻译").font(.title3.weight(.semibold))
                    Text(model.queuePaused ? "翻译队列已暂停（第 \(pos) 位）" : "前面还有 \(pos - 1) 篇，同时最多翻译 \(model.settings.maxConcurrentTranslations) 篇（可在设置中调整）")
                        .font(.system(size: 12)).foregroundStyle(.secondary)
                    HStack {
                        Button("立即开始") { model.startQueuedNow(paperId) }.buttonStyle(.borderedProminent)
                        Button("取消排队") { model.dequeue(paperId) }
                        Button("阅读原文") { mode = .original }
                    }
                    .controlSize(.large)
                }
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
                    Text(p.hasSource ? "将翻译 LaTeX 源码并重新编译，保留原论文的版式、公式和图表。"
                         : (p.sourceKind == .webPage ? "网页导入的文章：按网页结构逐段翻译，生成同样版式的中文 PDF 与逐段双语对照。" : "这篇论文没有 LaTeX 源码，将生成逐段双语对照。"))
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
    var width: CGFloat = 400
    var onAsk: () -> Void
    var onNote: () -> Void
    /// 译文的实际高度：卡片随内容伸缩，不再总是占满最大高度
    @State private var resultHeight: CGFloat = 24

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
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { resultHeight = $0 }
            }
            .frame(height: min(260, max(20, resultHeight)))
            HStack {
                Button("复制") { copyToPasteboard(assist.result) }.disabled(assist.result.isEmpty)
                Button("加入笔记", action: onNote).disabled(assist.result.isEmpty)
                Spacer()
                Button("继续追问", action: onAsk)
            }
            .controlSize(.small)
        }
        .padding(14)
        .frame(width: width)
        // 不透明背景：半透明材质叠在 PDF 正文上，两层文字会混在一起
        .background(Color(nsColor: .windowBackgroundColor), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(.separator.opacity(0.6), lineWidth: 0.5))
        .shadow(color: .black.opacity(0.18), radius: 20, y: 8)
    }

    var isExplain: Bool { if case .explain = assist.mode { return true }; return false }
}

/// 左下角：页码（点击跳页）、跳转后的“返回”按钮
struct PageIndicator: View {
    let ctl: PDFController
    /// 对照模式下只有当前操作的一侧显示跳页输入框
    let isActive: Bool
    @Binding var showGoToPage: Bool
    var onOpen: () -> Void
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        if ctl.pageCount > 0 {
            HStack(spacing: 6) {
                if showGoToPage && isActive {
                    HStack(spacing: 4) {
                        Text("跳到").foregroundStyle(.secondary)
                        TextField("页码", text: $text)
                            .textFieldStyle(.plain)
                            .frame(width: 38)
                            .multilineTextAlignment(.center)
                            .focused($focused)
                            .onSubmit { commit() }
                            .onExitCommand { showGoToPage = false }
                            .onAppear {
                                text = ""
                                DispatchQueue.main.async { focused = true }
                            }
                        Text("/ \(ctl.pageCount)").foregroundStyle(.secondary)
                    }
                    .font(.system(size: 11, weight: .medium).monospacedDigit())
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .background(.regularMaterial, in: Capsule())
                    .overlay(Capsule().strokeBorder(Palette.accent.opacity(0.6), lineWidth: 1))
                } else {
                    Button(action: onOpen) {
                        Text("\(ctl.pageIndex + 1) / \(ctl.pageCount)")
                            .font(.system(size: 11, weight: .medium).monospacedDigit())
                            .padding(.horizontal, 8).padding(.vertical, 3)
                            .background(.regularMaterial, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .help("跳到指定页（⌘L）")
                }
                if ctl.canGoBack {
                    Button { ctl.goBack() } label: {
                        HStack(spacing: 3) {
                            Image(systemName: "arrow.uturn.backward")
                            Text("返回")
                        }
                        .font(.system(size: 11, weight: .medium))
                        .lineLimit(1)
                        .fixedSize()
                        .padding(.horizontal, 8).padding(.vertical, 3)
                        .background(.regularMaterial, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .help("回到跳转前的位置（⌘[）")
                    .transition(.opacity)
                }
            }
            .padding(10)
            .animation(.snappy(duration: 0.15), value: ctl.canGoBack)
        }
    }

    func commit() {
        if let n = Int(text.trimmingCharacters(in: .whitespaces)), ctl.pageCount > 0 {
            ctl.go(to: min(max(1, n), ctl.pageCount) - 1)
        }
        showGoToPage = false
    }
}

/// 划词浮窗：放在选中文字的下方（放不下时放到上方），并始终留在阅读区内
struct AssistOverlay: View {
    let ctl: PDFController
    @Bindable var assist: SelectionAssist
    var onAsk: () -> Void
    var onNote: () -> Void
    @State private var cardHeight: CGFloat = 260

    var body: some View {
        if let r = ctl.assistAnchor {
            GeometryReader { geo in
                let w = min(400, max(240, geo.size.width - 24))
                let h = cardHeight
                let below = r.maxY + 10
                let above = r.minY - 10 - h
                let preferred = below + h <= geo.size.height - 8 ? below : (above >= 8 ? above : geo.size.height - h - 8)
                // 选中的文字滚出视野时，浮窗贴着上下边缘，不会跑到看不见的地方
                let y = min(max(8, preferred), max(8, geo.size.height - h - 8))
                let x = min(max(12, r.midX - w / 2), max(12, geo.size.width - w - 12))
                SelectionAssistCard(assist: assist, width: w, onAsk: onAsk, onNote: onNote)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { cardHeight = $0 }
                    .offset(x: x, y: y)
                    .transition(.opacity)
            }
        }
    }
}
