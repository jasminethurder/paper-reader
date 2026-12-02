import SwiftUI
import UniformTypeIdentifiers
import PaperCore

struct ContentView: View {
    @Environment(AppModel.self) private var model
    @State private var columns: NavigationSplitViewVisibility = .all
    @State private var dropTargeted = false

    var body: some View {
        @Bindable var model = model
        NavigationSplitView(columnVisibility: $columns) {
            SidebarView()
                .navigationSplitViewColumnWidth(min: 150, ideal: 230, max: 320)
        } content: {
            Group {
                if case .topic(let tid) = model.sidebar {
                    TopicFeedView(topicId: tid)
                } else {
                    PaperListView()
                }
            }
            .navigationSplitViewColumnWidth(min: 130, ideal: 360, max: 620)
        } detail: {
            Group {
                if case .topic(let tid) = model.sidebar {
                    TopicDetailView(topicId: tid)
                } else if let p = model.selectedPaper {
                    PaperDetailView(paperId: p.id, columns: $columns)
                        .id(p.id)
                } else if model.selection.count > 1 {
                    MultiSelectionView()
                } else {
                    WelcomeView()
                }
            }
            .splitGrip(.leading, width: 5)
        }
        .navigationSplitViewStyle(.balanced)
        .sheet(isPresented: $model.showAddSheet) {
            AddPaperView(prefill: model.addSheetPrefill)
                .environment(model)
        }
        .sheet(item: $model.organize) { OrganizeView(request: $0).environment(model) }
        .sheet(item: $model.folderDraft) { d in
            CollectionEditor(collection: PaperCollection(name: "", icon: "folder", colorHex: Palette.collectionColors.randomElement()!, parentId: d.parentId), isNew: true) {
                model.addFolder($0, papers: d.paperIds)
            }
            .environment(model)
        }
        .onDrop(of: [.fileURL, .url, .plainText], isTargeted: $dropTargeted) { providers in
            handleDrop(providers)
        }
        .overlay { if dropTargeted { DropOverlay().transition(.opacity) } }
        .animation(.easeOut(duration: 0.15), value: dropTargeted)
        .overlay(alignment: .bottom) { ToastStack().padding(.bottom, 18) }
        .confirmationDialog(deleteTitle, isPresented: Binding(get: { model.pendingDelete != nil }, set: { if !$0 { model.pendingDelete = nil } }), titleVisibility: .visible) {
            Button("移到废纸篓", role: .destructive) {
                if let ids = model.pendingDelete { model.deletePapers(ids) }
                model.pendingDelete = nil
            }
            Button("取消", role: .cancel) { model.pendingDelete = nil }
        } message: {
            Text("论文文件夹（PDF、译文、笔记、标注、对话）会移到废纸篓，可以撤销。")
        }
        .overlay(alignment: .top) { ClipboardBanner().padding(.top, 8) }
    }
}

// MARK: - 提示

struct ToastStack: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        VStack(spacing: 8) {
            ForEach(model.toasts) { t in
                ToastView(toast: t)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        // 鼠标停在提示上时暂停计时，方便阅读或点按钮
        .onHover { model.setToastHovered($0) }
    }
}

struct ToastView: View {
    @Environment(AppModel.self) private var model
    let toast: Toast
    @State private var showDetail = false

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: toast.isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                .foregroundStyle(toast.isError ? .orange : .green)
            Text(toast.message).font(.system(size: 12.5)).lineLimit(3)
            if toast.isError {
                Button("详情") { showDetail = true }
                    .buttonStyle(.borderless)
                    .controlSize(.small)
                    .popover(isPresented: $showDetail, arrowEdge: .top) {
                        ToastDetail(text: toast.detail ?? toast.message)
                    }
                    // 看详情时这条提示不消失（详情是单独的小窗，鼠标移进去会被当成离开了提示）
                    .onChange(of: showDetail) { _, open in model.setToastPinned(toast.id, open) }
                Button { copyToPasteboard(toast.detail ?? toast.message); model.toast("已复制错误信息") } label: {
                    Image(systemName: "doc.on.doc")
                }
                .buttonStyle(.borderless)
                .controlSize(.small)
                .help("复制错误信息")
            }
            if let label = toast.actionLabel, let action = toast.action {
                Button(label) {
                    action()
                    model.dismissToast(toast.id)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            }
            Button { model.dismissToast(toast.id) } label: { Image(systemName: "xmark").font(.system(size: 9, weight: .semibold)) }
                .buttonStyle(.borderless)
                .foregroundStyle(.secondary)
                .help("关闭")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .background(.regularMaterial, in: Capsule())
        .overlay(Capsule().strokeBorder(.separator.opacity(0.5), lineWidth: 0.5))
        .shadow(color: .black.opacity(0.12), radius: 12, y: 4)
        .frame(maxWidth: 600)
    }
}

struct ToastDetail: View {
    let text: String
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ScrollView {
                Text(text)
                    .font(.system(size: 12, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 260)
            HStack {
                Spacer()
                Button("复制") { copyToPasteboard(text) }.controlSize(.small)
            }
        }
        .padding(14)
        .frame(width: 440)
    }
}

extension ContentView {
    /// 处理拖入窗口的内容：本地文件 / arXiv 链接
    func handleDrop(_ providers: [NSItemProvider]) -> Bool {
        var handled = false
        for p in providers {
            if p.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                handled = true
                _ = p.loadObject(ofClass: URL.self) { url, _ in
                    guard let url else { return }
                    Task { @MainActor in model.importFiles([url]) }
                }
            } else if p.canLoadObject(ofClass: URL.self) {
                handled = true
                _ = p.loadObject(ofClass: URL.self) { url, _ in
                    guard let url else { return }
                    Task { @MainActor in model.addLink(url.absoluteString) }
                }
            } else if p.canLoadObject(ofClass: String.self) {
                handled = true
                _ = p.loadObject(ofClass: String.self) { s, _ in
                    guard let s else { return }
                    Task { @MainActor in if AppModel.canAddLink(s) { model.addLink(s) } }
                }
            }
        }
        return handled
    }

    var deleteTitle: String {
        guard let ids = model.pendingDelete else { return "" }
        if ids.count == 1, let p = model.paper(ids.first) { return "将「\(p.displayTitle.prefix(40))」移到废纸篓？" }
        return "将 \(ids.count) 篇论文移到废纸篓？"
    }
}

struct ClipboardBanner: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        if let s = model.clipboardSuggestion, let id = ArxivID.parse(s) {
            HStack(spacing: 10) {
                Image(systemName: "doc.on.clipboard").foregroundStyle(Palette.accent)
                Text("检测到剪贴板中的 arXiv 论文 **\(id.versioned)**").font(.system(size: 12.5))
                Button("添加并翻译") { model.addArxiv(s) }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                Button { model.dismissClipboard() } label: { Image(systemName: "xmark") }
                    .buttonStyle(.borderless)
                    .controlSize(.small)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(.regularMaterial, in: Capsule())
            .overlay(Capsule().strokeBorder(.separator.opacity(0.5), lineWidth: 0.5))
            .shadow(color: .black.opacity(0.1), radius: 10, y: 3)
            .transition(.move(edge: .top).combined(with: .opacity))
        }
    }
}

// MARK: - 欢迎页

struct WelcomeView: View {
    @Environment(AppModel.self) private var model
    @State private var input = ""

    var body: some View {
        VStack(spacing: 22) {
            ZStack {
                RoundedRectangle(cornerRadius: 26, style: .continuous)
                    .fill(LinearGradient(colors: [Color(hex: "#5B7CFA"), Color(hex: "#8E6CF0")], startPoint: .topLeading, endPoint: .bottomTrailing))
                    .frame(width: 92, height: 92)
                    .shadow(color: Color(hex: "#5B7CFA").opacity(0.35), radius: 18, y: 8)
                Image(systemName: "character.book.closed.zh")
                    .font(.system(size: 42, weight: .medium))
                    .foregroundStyle(.white)
            }
            VStack(spacing: 6) {
                Text("Paper Reader").font(.system(size: 26, weight: .bold, design: .rounded))
                Text("粘贴 arXiv 链接，自动下载、翻译成中文 PDF，并用 Codex 精读").foregroundStyle(.secondary)
            }
            HStack(spacing: 8) {
                Image(systemName: "link").foregroundStyle(.secondary)
                TextField("arXiv 链接、论文网页或 PDF 链接", text: $input)
                    .textFieldStyle(.plain)
                    .font(.system(size: 14))
                    .onSubmit(add)
                Button("添加", action: add)
                    .buttonStyle(.borderedProminent)
                    .disabled(!AppModel.canAddLink(input))
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .frame(maxWidth: 520)
            .background(.background, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(.separator, lineWidth: 0.5))

            HStack(spacing: 28) {
                feature("arrow.down.doc", "自动下载", "PDF + LaTeX 源码")
                feature("character.book.closed.zh", "中文 PDF", "翻译源码后重新编译")
                feature("sparkles", "AI 精读", "创新点、方法、实验")
                feature("bubble.left.and.text.bubble.right", "论文对话", "选模型与思考强度")
            }
            .padding(.top, 8)

            StatusChecklist()
                .frame(maxWidth: 520)
        }
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.background)
        #if DEMO
        .onChange(of: DemoHooks.shared.importText) { _, t in if let t { input = t } }
        .onChange(of: DemoHooks.shared.submitImport) { _, _ in add() }
        #endif
    }

    private func add() {
        guard AppModel.canAddLink(input) else { return }
        model.addLink(input)
        input = ""
    }

    private func feature(_ symbol: String, _ title: String, _ sub: String) -> some View {
        VStack(spacing: 6) {
            Image(systemName: symbol).font(.system(size: 20)).foregroundStyle(Palette.accent)
                .frame(width: 44, height: 44)
                .background(Palette.accent.opacity(0.1), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            Text(title).font(.system(size: 12.5, weight: .semibold))
            Text(sub).font(.system(size: 11)).foregroundStyle(.secondary)
        }
        .frame(width: 110)
    }
}

/// 环境检查清单
struct StatusChecklist: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            row(ok: model.codexState.isReady, checking: model.codexState == .checking,
                title: codexTitle, hint: "需要安装 Codex CLI 并登录：npm i -g @openai/codex && codex login")
            row(ok: model.toolchain.hasAny, checking: false,
                title: model.toolchain.hasAny ? "TeX 已就绪（\(model.toolchain.available.map(\.rawValue).joined(separator: " / "))）" : "未检测到 TeX",
                hint: "没有 TeX 时只能生成双语网页视图。可安装 MacTeX，或在设置中一键安装 Tectonic")
            if model.toolchain.hasAny {
                row(ok: model.cjkReport?.ok ?? false, checking: model.cjkChecking || model.cjkReport == nil,
                    title: cjkTitle,
                    hint: model.cjkReport.map { CJKDoctor.fixHint($0) } ?? "")
            }
        }
        .padding(14)
        .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    var cjkTitle: String {
        guard let r = model.cjkReport else { return "正在检查中文排版…" }
        if let b = r.best { return "中文排版正常（\(b.0.rawValue)，\(b.0 == .pdflatex ? "文鼎字体" : b.1.summary)）" }
        return "中文排版有问题：生成的中文 PDF 可能出现方块"
    }

    var codexTitle: String {
        switch model.codexState {
        case .checking: return "正在检查 Codex…"
        case .ready(let v): return "Codex 已连接（\(v)，\(model.models.count) 个模型可用）"
        case .missing: return "未找到 Codex CLI"
        case .error(let e): return "Codex 错误：\(e)"
        }
    }

    @ViewBuilder
    func row(ok: Bool, checking: Bool, title: String, hint: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            if checking { ProgressView().controlSize(.small).frame(width: 16) }
            else { Image(systemName: ok ? "checkmark.circle.fill" : "exclamationmark.circle.fill").foregroundStyle(ok ? .green : .orange) }
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 12.5, weight: .medium))
                if !ok && !checking {
                    Text(hint).font(.system(size: 11)).foregroundStyle(.secondary).textSelection(.enabled)
                }
            }
            Spacer()
            if !ok && !checking {
                Button("设置") { openSettings() }.controlSize(.small)
            }
        }
    }
}

struct MultiSelectionView: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: "square.stack.3d.up").font(.system(size: 40)).foregroundStyle(.secondary)
            Text("已选择 \(model.selection.count) 篇论文").font(.title3.weight(.semibold))
            HStack {
                Menu("移到文件夹") { MoveToFolderItems(ids: model.selection) }
                    .fixedSize()
                Button("自动归类…") { model.organize = OrganizeRequest(paperIds: model.selection.sorted()) }
                Button("全部翻译") {
                    for id in model.selection.sorted() { model.translate(id) }
                    let queued = model.selection.filter { model.queuePosition($0) != nil }.count
                    if queued > 0 { model.toast("\(model.selection.count - queued) 篇开始翻译，\(queued) 篇排队（侧边栏底部可查看队列）") }
                }
                Button("全部总结") { for id in model.selection { model.summarize(id) } }
                Button("移到废纸篓…", role: .destructive) { model.requestDelete(model.selection) }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}


/// 拖入文件时的提示层
struct DropOverlay: View {
    var body: some View {
        ZStack {
            Rectangle().fill(.ultraThinMaterial).opacity(0.9)
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(Palette.accent, style: StrokeStyle(lineWidth: 2.5, dash: [9, 6]))
                .padding(24)
            VStack(spacing: 14) {
                Image(systemName: "tray.and.arrow.down.fill").font(.system(size: 44)).foregroundStyle(Palette.accent)
                Text("松开以导入").font(.system(size: 20, weight: .semibold))
                VStack(alignment: .leading, spacing: 6) {
                    Label("PDF：AI 识别标题作者，翻译为逐段双语", systemImage: "doc.richtext")
                    Label("LaTeX 工程（文件夹 / .zip / .tar.gz / .tex）：编译原文并翻译成保留版式的中文 PDF", systemImage: "chevron.left.forwardslash.chevron.right")
                    Label("arXiv 链接：自动下载；其它网页（技术报告、博客）：提取正文后翻译", systemImage: "link")
                }
                .font(.system(size: 12.5))
                .foregroundStyle(.secondary)
            }
        }
        .allowsHitTesting(false)
    }
}
