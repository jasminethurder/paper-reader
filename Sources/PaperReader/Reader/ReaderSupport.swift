import SwiftUI
import PDFKit
import PaperCore

// MARK: - 菜单栏“阅读”菜单

/// 当前窗口里阅读区提供给菜单栏的操作（⌘1–4、⌘L、⌘[、⌘] 等）
struct ReaderActions {
    var paperId: String
    var mode: ReadingMode
    /// 这篇论文可用的模式（网页导入的论文多两种）
    var modes: [ReadingMode]
    var isPDF: Bool
    var canGoBack: Bool
    var canGoForward: Bool
    var navVisible: Bool
    var setMode: (ReadingMode) -> Void
    var goBack: () -> Void
    var goForward: () -> Void
    var goToPage: () -> Void
    var toggleNav: () -> Void
    var openInspector: (InspectorTab) -> Void = { _ in }
    /// 独立的论文窗口（没有侧边栏和标签）
    var standalone = false
}

struct ReaderActionsKey: FocusedValueKey {
    typealias Value = ReaderActions
}

extension FocusedValues {
    var readerActions: ReaderActions? {
        get { self[ReaderActionsKey.self] }
        set { self[ReaderActionsKey.self] = newValue }
    }
}

struct ReaderCommands: Commands {
    let model: AppModel
    @FocusedValue(\.readerActions) private var reader

    private var canCycle: Bool { reader?.standalone != true && model.canCloseTab }

    var body: some Commands {
        CommandMenu("阅读") {
            ForEach(Array((reader?.modes ?? ReadingMode.standard).enumerated()), id: \.element) { k, m in
                Button {
                    reader?.setMode(m)
                } label: {
                    if reader?.mode == m { Label(m.label, systemImage: "checkmark") } else { Text(m.label) }
                }
                .keyboardShortcut(KeyEquivalent(Character(String(k + 1))), modifiers: .command)
                .disabled(reader == nil)
            }
            Divider()
            Button("跳到指定页…") { reader?.goToPage() }
                .keyboardShortcut("l", modifiers: .command)
                .disabled(reader?.isPDF != true)
            Button("返回") { reader?.goBack() }
                .keyboardShortcut("[", modifiers: .command)
                .disabled(reader?.canGoBack != true)
            Button("前进") { reader?.goForward() }
                .keyboardShortcut("]", modifiers: .command)
                .disabled(reader?.canGoForward != true)
            Divider()
            Button(reader?.navVisible == true ? "隐藏目录与缩略图" : "显示目录与缩略图") { reader?.toggleNav() }
                .keyboardShortcut("t", modifiers: [.command, .option])
                .disabled(reader == nil)
            Button("专注阅读") { model.focusReading.toggle() }
                .keyboardShortcut("f", modifiers: [.command, .shift])
                .disabled(reader == nil || reader?.standalone == true)
            Divider()
            Button("下一个标签") { model.cycleTab(1) }
                .keyboardShortcut(.tab, modifiers: .control)
                .disabled(!canCycle)
            Button("上一个标签") { model.cycleTab(-1) }
                .keyboardShortcut(.tab, modifiers: [.control, .shift])
                .disabled(!canCycle)
            // 按键由 AppModel.handleCloseKey 处理，这里只是让它在菜单里找得到
            Button("关闭标签") { if let id = model.selectedPaper?.id { model.closeTab(id) } }
                .keyboardShortcut("w", modifiers: .command)
                .disabled(!canCycle)
            Divider()
            Text("空格 / ⇧空格 翻页，J / K 小步滚动")
        }
    }
}

extension Notification.Name {
    /// 退出前请阅读区立即保存阅读位置
    static let saveReaderState = Notification.Name("PaperReader.saveReaderState")
}

// MARK: - 目录与缩略图

struct PDFNavPanel: View {
    let controller: PDFController
    @Binding var tab: String

    var body: some View {
        VStack(spacing: 0) {
            Picker("", selection: $tab) {
                Text("目录").tag("outline")
                Text("缩略图").tag("thumbs")
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(8)
            Divider()
            if tab == "thumbs" {
                PDFThumbnails(controller: controller, revision: controller.viewRevision)
            } else if controller.outline.isEmpty {
                ContentUnavailableView {
                    Label("没有目录", systemImage: "list.bullet.indent")
                } description: {
                    Text(controller.isLoading ? "正在加载…" : "这份 PDF 没有内置目录")
                } actions: {
                    Button("查看缩略图") { tab = "thumbs" }.controlSize(.small)
                }
            } else {
                PDFOutlineList(controller: controller)
            }
        }
        .background(Palette.pane)
    }
}

struct PDFOutlineList: View {
    let controller: PDFController

    var body: some View {
        let current = currentNodeID
        List(controller.outline, children: \.children) { node in
            Button {
                if let d = node.destination { controller.go(to: d) } else if node.page >= 0 { controller.go(to: node.page) }
            } label: {
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text(node.title)
                        .font(.system(size: 12, weight: node.id == current ? .semibold : .regular))
                        .foregroundStyle(node.id == current ? Palette.accent : .primary)
                        .lineLimit(2)
                    Spacer(minLength: 4)
                    if node.page >= 0 {
                        Text("\(node.page + 1)").font(.system(size: 10.5).monospacedDigit()).foregroundStyle(.tertiary)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .listStyle(.sidebar)
    }

    /// 当前所在的章节：页码不超过当前页的最后一项
    var currentNodeID: Int? {
        let page = controller.pageIndex
        var best: (page: Int, id: Int)?
        func walk(_ nodes: [PDFOutlineNode]) {
            for n in nodes {
                if n.page >= 0, n.page <= page, best == nil || n.page >= best!.page { best = (n.page, n.id) }
                if let c = n.children { walk(c) }
            }
        }
        walk(controller.outline)
        return best?.id
    }
}

/// PDFKit 自带的缩略图视图，绑定到当前的 PDFView
struct PDFThumbnails: NSViewRepresentable {
    let controller: PDFController
    /// PDFView 重建时变化，触发重新绑定
    let revision: Int

    func makeNSView(context: Context) -> PDFThumbnailView {
        let t = PDFThumbnailView()
        t.thumbnailSize = CGSize(width: 150, height: 196)
        t.maximumNumberOfColumns = 1
        t.backgroundColor = .clear
        t.allowsDragging = false
        t.allowsMultipleSelection = false
        t.pdfView = controller.view
        return t
    }

    func updateNSView(_ t: PDFThumbnailView, context: Context) {
        if t.pdfView !== controller.view { t.pdfView = controller.view }
    }
}

// MARK: - 段落对齐缓存

/// 对照模式的段落对齐：在后台计算，按文件版本缓存在内存里
actor PDFAlignmentCache {
    static let shared = PDFAlignmentCache()
    private var cache: [String: PDFAlignment] = [:]
    private var running: [String: Task<PDFAlignment?, Never>] = [:]

    func alignment(key: String, files: PaperFiles) async -> PDFAlignment? {
        if let a = cache[key] { return a }
        if let t = running[key] { return await t.value }
        let task = Task.detached(priority: .utility) { () -> PDFAlignment? in
            guard let data = try? Data(contentsOf: files.segments),
                  let doc = try? JSONDecoder().decode(SegmentedDocument.self, from: data),
                  let original = PDFDocument(url: files.originalPDF),
                  let translated = PDFDocument(url: files.translatedPDF) else { return nil }
            let pairs = PDFAligner.pairs(from: doc)
            guard !pairs.isEmpty else { return nil }
            return PDFAligner.align(original: original, translated: translated, pairs: pairs)
        }
        running[key] = task
        let result = await task.value
        running[key] = nil
        if let result {
            if cache.count > 12 { cache.removeAll() }
            cache[key] = result
        }
        return result
    }
}

// MARK: - 小组件

/// 列表里的阅读进度小圆环
struct ProgressRing: View {
    var value: Double
    var body: some View {
        ZStack {
            Circle().stroke(.secondary.opacity(0.25), lineWidth: 1.6)
            Circle().trim(from: 0, to: max(0.02, min(1, value)))
                .stroke(Palette.accent, style: StrokeStyle(lineWidth: 1.6, lineCap: .round))
                .rotationEffect(.degrees(-90))
        }
        .frame(width: 10, height: 10)
    }
}
