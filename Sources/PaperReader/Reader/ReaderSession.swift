import SwiftUI
import PaperCore

/// 一篇论文在阅读区里的状态。切到别的论文再回来时原样恢复（模式、位置、缩放、查找、划词结果），
/// 已解析的 PDF 也留着，不用重新读盘
@Observable
@MainActor
final class ReaderSession {
    let paperId: String
    var mode: ReadingMode = .translated
    var tab: InspectorTab = .summary
    let originalCtl = PDFController()
    let translatedCtl = PDFController()
    let assist = SelectionAssist()
    var chatQuote: String?
    var searchText = ""
    var showSearch = false
    /// 最近操作的是哪份 PDF
    var lastFocused = "original"
    var bilingualJump: BilingualJump?
    /// 划词浮窗属于哪个 PDF（"original" / "translated"），nil 表示放在右下角
    var assistDoc: String?
    var showGoToPage = false
    /// 中文 PDF 提取不出汉字（旧版本编译的方块 / 空白页）
    var brokenTranslation = false
    /// “网页 / 网页翻译”模式共用的网页（切换模式不重新加载）
    @ObservationIgnored let livePage = LivePageHolder()
    @ObservationIgnored var initialized = false
    /// 想用的模式当时还不能用（例如译文没好），先显示了别的；下次打开时重新判断
    @ObservationIgnored var fallbackMode = false

    init(paperId: String) { self.paperId = paperId }

    /// 请阅读区做一件事（⌘K 的全文结果、AI 回答的出处）。论文还没显示时先记下，显示后再做
    enum Request: Equatable {
        case find(String, translated: Bool)
        case tab(InspectorTab)
        case annotation(doc: String, id: String)
        /// 在原文里找到这句话并高亮
        case source(String)
    }
    private(set) var request: Request?
    private(set) var requestTick = 0
    func ask(_ r: Request) { request = r; requestTick += 1 }
    func takeRequest() -> Request? { defer { request = nil }; return request }

    /// 用户翻动过 PDF（不只是点开看了一眼）
    var wasRead: Bool { originalCtl.userMoved || translatedCtl.userMoved }
}

/// 主窗口里打开的标签
struct ReaderTabs: Codable, Equatable {
    static let limit = 10
    var open: [String] = []
    /// 单击列表打开、还没开始读的那一个：再点别的论文会替换它，不会越攒越多
    var preview: String?

    /// 打开（或切换到）一篇论文
    mutating func show(_ id: String, after current: String?) {
        guard !open.contains(id) else { return }
        if let p = preview, let i = open.firstIndex(of: p) {
            open[i] = id
        } else if let c = current, let i = open.firstIndex(of: c) {
            open.insert(id, at: i + 1)
        } else {
            open.append(id)
        }
        preview = id
        // 太多时关掉最左边的（不关当前这篇）
        while open.count > Self.limit, let i = open.firstIndex(where: { $0 != id }) { open.remove(at: i) }
    }

    mutating func pin(_ id: String) { if preview == id { preview = nil } }

    /// 关闭标签，返回接下来该显示哪一篇
    mutating func close(_ id: String) -> String? {
        guard let i = open.firstIndex(of: id) else { return nil }
        open.remove(at: i)
        if preview == id { preview = nil }
        return open.isEmpty ? nil : open[min(i, open.count - 1)]
    }

    func neighbor(of id: String, _ delta: Int) -> String? {
        guard open.count > 1, let i = open.firstIndex(of: id) else { return nil }
        return open[(i + delta + open.count) % open.count]
    }
}

extension AppModel {
    /// 主窗口里这篇论文的阅读状态。最多保留 6 篇，更早的释放掉（位置、模式已经存进文献库）
    func readerSession(for id: String) -> ReaderSession {
        readerSessionOrder.removeAll { $0 == id }
        readerSessionOrder.append(id)
        if let s = readerSessions[id] { return s }
        let s = ReaderSession(paperId: id)
        readerSessions[id] = s
        while readerSessionOrder.count > 6 {
            let old = readerSessionOrder.removeFirst()
            readerSessions[old] = nil
        }
        return s
    }

    func showInTabs(_ id: String, from old: String?) {
        // 预览标签里的论文已经开始读了：留下它，不要被新点开的替换掉
        if let p = tabs.preview, p != id, readerSessions[p]?.wasRead == true { tabs.pin(p) }
        tabs.show(id, after: old)
    }

    /// 切换到某个标签。侧边栏停在领域追踪时先回到文献库，否则看不到论文
    func activateTab(_ id: String) {
        if case .topic = sidebar { sidebar = .all }
        selection = [id]
    }

    func closeTab(_ id: String) {
        let active = selectedPaper?.id == id
        let next = tabs.close(id)
        if active { if let next { activateTab(next) } else { selection = [] } }
    }

    func cycleTab(_ delta: Int) {
        guard let cur = selectedPaper?.id, let next = tabs.neighbor(of: cur, delta) else { return }
        activateTab(next)
    }

    /// ⌘W：主窗口里开着两个以上标签时关标签，其他情况照常关窗口；⇧⌘W 总是关窗口。处理了返回 true
    func handleCloseKey(_ e: NSEvent) -> Bool {
        let mods = e.modifierFlags.intersection([.command, .option, .control, .shift])
        guard mods.contains(.command), e.charactersIgnoringModifiers?.lowercased() == "w", let w = e.window else { return false }
        if w is FloatingPanel { w.close(); return true }
        if mods == [.command, .shift] { w.performClose(nil); return true }
        guard mods == .command, w.identifier?.rawValue == "main", w.attachedSheet == nil, canCloseTab, let id = selectedPaper?.id else { return false }
        closeTab(id)
        return true
    }

    var canCloseTab: Bool {
        if case .topic = sidebar { return false }
        guard let cur = selectedPaper?.id else { return false }
        return tabs.open.count >= 2 && tabs.open.contains(cur)
    }
}

/// 阅读区上方的标签栏（两篇以上才出现）
struct ReaderTabStrip: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow
    let activeId: String

    var body: some View {
        GeometryReader { geo in
            let papers = model.tabs.open.compactMap { model.paper($0) }
            let width = Self.tabWidth(papers.count, in: geo.size.width)
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 4) {
                        ForEach(papers) { p in
                            TabItem(paper: p, active: p.id == activeId, preview: model.tabs.preview == p.id, width: width)
                                .id(p.id)
                                .contextMenu { menu(p) }
                        }
                    }
                    .padding(.horizontal, 8)
                    .frame(maxHeight: .infinity)
                }
                // 切换论文时标签栏会重建，排版之后再滚动才有效；宽度变了（开关右侧面板）也要看得见当前标签
                .task(id: "\(activeId)|\(Int(geo.size.width))|\(papers.count)") { proxy.scrollTo(activeId) }
            }
        }
        .frame(height: 32)
        .background(Palette.bar)
    }

    /// 标签多了就变窄，窄到看不出标题时才需要左右滚动
    static func tabWidth(_ count: Int, in width: CGFloat) -> CGFloat {
        min(190, max(96, (width - 16 - CGFloat(max(0, count - 1)) * 4) / CGFloat(max(1, count))))
    }

    @ViewBuilder
    private func menu(_ p: Paper) -> some View {
        if model.tabs.preview == p.id { Button("保留这个标签") { model.tabs.pin(p.id) } }
        Button("在新窗口中打开") { openWindow(id: "paper", value: p.id) }
        Divider()
        Button("关闭") { model.closeTab(p.id) }
        Button("关闭其他标签") {
            model.activateTab(p.id)
            model.tabs = ReaderTabs(open: [p.id])
        }
    }
}

private struct TabItem: View {
    @Environment(AppModel.self) private var model
    let paper: Paper
    let active: Bool
    let preview: Bool
    let width: CGFloat
    @State private var hover = false

    var body: some View {
        HStack(spacing: 0) {
            Text(paper.shownTitle)
                .font(.system(size: 11.5, weight: active ? .semibold : .regular))
                .italic(preview)
                .lineLimit(1)
                .truncationMode(.tail)
                .padding(.leading, 10)
                .padding(.trailing, 5)
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
                // 点击只加在标题上。加在整个标签上时，点「×」会同时触发切换，刚关掉的又被打开
                .onTapGesture(count: 2) { model.tabs.pin(paper.id) }
                .simultaneousGesture(TapGesture().onEnded { if !active { model.activateTab(paper.id) } })
            Button { model.closeTab(paper.id) } label: {
                Image(systemName: "xmark").font(.system(size: 8, weight: .bold)).frame(width: 14, height: 14)
                    .background(hover ? Color.primary.opacity(0.08) : .clear, in: RoundedRectangle(cornerRadius: 4))
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .opacity(hover || active ? 1 : 0)
            .help("关闭标签（⌘W）")
        }
        .padding(.trailing, 5)
        .frame(height: 24)
        .frame(maxWidth: width)
        .foregroundStyle(active ? .primary : .secondary)
        .background(active ? Palette.accent.opacity(0.14) : (hover ? Color.primary.opacity(0.05) : .clear), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        .contentShape(Rectangle())
        .onHover { hover = $0 }
        .help(paper.displayTitle + (preview ? "\n（预览：开始阅读后会保留，双击立即保留）" : ""))
    }
}
