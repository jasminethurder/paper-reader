import SwiftUI
import PDFKit
import PaperCore

enum SelectionAction {
    case highlight(String)
    case underline(String)
    case translate
    case explain
    case ask
    case note
    case copy
    /// 看这一段的译文 / 原文（不调用模型，直接取已有的翻译）
    case peek
}

struct PDFScrollPosition {
    let page: Int
    let offset: CGFloat

    func mapped(from sourceCount: Int, to targetCount: Int) -> Self {
        guard sourceCount != targetCount else { return self }
        let progress = (CGFloat(page) + offset) / CGFloat(sourceCount)
        let target = progress * CGFloat(targetCount)
        let targetPage = min(Int(target), targetCount - 1)
        return Self(page: targetPage, offset: target - CGFloat(targetPage))
    }
}

/// 连接 SwiftUI 与 PDFView 的控制器
@Observable
@MainActor
final class PDFController {
    @ObservationIgnored weak var view: ReaderPDFView?
    @ObservationIgnored weak var coordinator: PDFKitView.Coordinator?
    var pageIndex = 0
    var pageCount = 0
    var selectedText = ""
    var searchResults: [PDFSelection] = []
    var searchIndex = 0
    var searchText = ""
    /// 正在后台查找
    var searching = false
    /// 正在后台解析 PDF
    var isLoading = false
    /// 跳转历史（点链接、目录跳转后可以返回）
    var canGoBack = false
    var canGoForward = false
    /// PDF 自带的目录
    var outline: [PDFOutlineNode] = []
    /// PDFView 重建时递增（缩略图侧栏据此重新绑定）
    var viewRevision = 0
    /// 划词浮窗的定位：选中文字在 PDF 视图中的位置（左上角为原点）
    var assistAnchor: CGRect?
    /// 划词工具条的定位：鼠标松开、选中了文字之后才有
    var selectionAnchor: CGRect?
    /// 对照模式下按段落对齐的锚点数（0 表示按页码比例对齐）
    var alignedAnchors = 0
    /// 段落地图已准备好（可以看某一段的译文 / 原文）
    var canPeek = false
    /// 每一段在这份 PDF 里的位置（后台生成）
    @ObservationIgnored var paragraphs: ParagraphMap? { didSet { coordinator?.paragraphLines = [:] } }
    /// 看某一段的译文 / 原文：参数是段落编号（nil 表示这个位置没有认出段落）和它在视图里的位置
    @ObservationIgnored var onPeek: ((Int?, NSRect) -> Void)?
    /// 对照模式：鼠标停在一段上时，两侧一起标出
    @ObservationIgnored var hoverParagraph = true
    /// 加了标注（标签栏据此把预览标签变成固定标签）
    @ObservationIgnored var onAnnotated: (() -> Void)?
    /// 引用链接的卡片：查文献库、打开、加入
    @ObservationIgnored var citations: CitationActions?
    /// 手动缩放过的比例，单独看和左右对照分开记（没有记录 = 适合宽度）
    enum Layout: CaseIterable { case single, split }
    @ObservationIgnored var scales: [Layout: CGFloat] = [:]
    @ObservationIgnored var layout = Layout.single
    @ObservationIgnored var savedScale: CGFloat? {
        get { scales[layout] }
        set { scales[layout] = newValue }
    }
    @ObservationIgnored var onAction: ((SelectionAction, String, Int) -> Void)?
    /// 鼠标松开、完成一次选择时调用（用于“选中即翻译”）
    @ObservationIgnored var onSelectionFinished: ((String, Int) -> Void)?
    @ObservationIgnored var assistSelection: PDFSelection?
    /// 对照模式：段落对齐结果，以及本文档在其中是哪一侧
    @ObservationIgnored var alignment: PDFAlignment?
    @ObservationIgnored var alignmentSide: PDFAlignment.Side = .a
    /// 对照模式点击段落时，让另一侧高亮对应段落
    @ObservationIgnored var clickToLocate = true
    @ObservationIgnored var scrollPosition: PDFScrollPosition?
    @ObservationIgnored var lastReadingUse: TimeInterval = 0
    /// 用户是否在这次打开后亲自移动过位置（滚动、翻页、跳转）。
    /// 只是打开、恢复位置、改变窗口大小时不算，避免把阅读进度覆盖成 0
    @ObservationIgnored var userMoved = false
    /// 已解析的文档：切换阅读模式时 PDFView 会被重建，复用它就不用重新从磁盘解析
    @ObservationIgnored var cachedDocument: (token: String, doc: PDFDocument)?
    /// 我们加到文档上的标注（复用文档时据此移除旧的，避免重复）
    @ObservationIgnored var cachedRendered: [String: [PDFAnnotation]] = [:]
    @ObservationIgnored private var searchTask: Task<Void, Never>?
    /// 查找用的每页文字，换了文档就清空
    @ObservationIgnored var pageTexts: [Int: String] = [:]

    /// 视图还没准备好时（刚切换阅读模式、文档还在解析）先记下要跳到的位置，文档装好后再跳
    @ObservationIgnored var pendingJump: (page: Int, rect: CGRect?)?

    /// 跳到某页（可选：页内某个区域）。视图没准备好时等文档加载完成再跳，而不是靠固定延时
    func requestJump(page: Int, rect: CGRect? = nil) {
        if let v = view, v.window != nil, v.document != nil, !isLoading {
            if let rect { go(to: page, rect: rect) } else { go(to: page) }
        } else {
            pendingJump = (page, rect)
        }
    }

    func go(to page: Int, animated: Bool = false) {
        guard let v = view, let doc = v.document, page >= 0, page < doc.pageCount, let p = doc.page(at: page) else { return }
        v.go(to: p)
        coordinator?.synchronizeFromViewport()
    }

    func go(to page: Int, rect: CGRect) {
        guard let v = view, let doc = v.document, let p = doc.page(at: page) else { return }
        let dest = PDFDestination(page: p, at: CGPoint(x: rect.minX, y: rect.maxY + 40))
        v.go(to: dest)
        coordinator?.synchronizeFromViewport()
    }

    func go(to destination: PDFDestination) {
        guard let v = view else { return }
        v.go(to: destination)
        coordinator?.synchronizeFromViewport()
    }

    func goBack() {
        guard let v = view, v.canGoBack else { return }
        v.goBack(nil)
        coordinator?.synchronizeFromViewport()
    }

    func goForward() {
        guard let v = view, v.canGoForward else { return }
        v.goForward(nil)
        coordinator?.synchronizeFromViewport()
    }

    /// 键盘翻页：正数向下
    func scrollPage(_ direction: Int) { view?.scrollContent(pages: CGFloat(direction)) }

    /// 当前阅读进度（0...1）
    var progress: Double? {
        guard pageCount > 0, let p = scrollPosition else { return nil }
        return min(1, max(0, (Double(p.page) + Double(p.offset)) / Double(pageCount)))
    }

    /// 记下当前选中的文字，划词浮窗会跟着它定位
    func captureAssistAnchor() {
        assistSelection = view?.currentSelection?.copy() as? PDFSelection
        updateAssistAnchor()
    }

    func clearAssistAnchor() {
        assistSelection = nil
        if assistAnchor != nil { assistAnchor = nil }
    }

    func updateAssistAnchor() {
        guard let v = view, let sel = assistSelection, let page = sel.pages.first else {
            if assistAnchor != nil { assistAnchor = nil }
            return
        }
        let r = v.convert(sel.bounds(for: page), from: page)
        let top = v.isFlipped ? r.minY : v.bounds.height - r.maxY
        let rect = CGRect(x: r.minX, y: top, width: r.width, height: r.height).integral
        if rect != assistAnchor { assistAnchor = rect }
    }

    /// 划词工具条跟着选中的文字走
    func updateSelectionAnchor() {
        guard let v = view, let sel = v.currentSelection, sel.string?.isEmpty == false, let page = sel.pages.first else {
            if selectionAnchor != nil { selectionAnchor = nil }
            return
        }
        let r = v.convert(sel.bounds(for: page), from: page)
        let top = v.isFlipped ? r.minY : v.bounds.height - r.maxY
        let rect = CGRect(x: r.minX, y: top, width: r.width, height: r.height).integral
        if rect != selectionAnchor { selectionAnchor = rect }
    }

    func clearSelection() {
        view?.clearSelection()
        if selectionAnchor != nil { selectionAnchor = nil }
    }

    func zoomIn() { view?.zoomIn(nil); rememberScale() }
    func zoomOut() { view?.zoomOut(nil); rememberScale() }
    func fitWidth() { view?.autoScales = true; savedScale = nil }
    private func rememberScale() {
        guard let v = view else { return }
        v.autoScales = false
        savedScale = v.scaleFactor
    }

    /// 在 PDF 里找到一句话（AI 回答的出处、全文查找的结果）：滚动过去并闪一下
    func reveal(_ pieces: [ParagraphMap.Piece]) {
        guard let first = pieces.first else { return }
        if let v = view, v.window != nil, v.document != nil, !isLoading {
            coordinator?.flash(pieces)
        } else {
            pendingReveal = pieces
            pendingJump = (first.page, nil)
        }
    }
    @ObservationIgnored var pendingReveal: [ParagraphMap.Piece]?
    @ObservationIgnored var pendingSearch: String?

    func apply(_ action: SelectionAction) {
        guard let v = view, let sel = v.currentSelection, let text = sel.string, !text.isEmpty else { return }
        let page = sel.pages.first.flatMap { v.document?.index(for: $0) } ?? pageIndex
        switch action {
        case .highlight(let hex): coordinator?.addAnnotation(kind: .highlight, colorHex: hex)
        case .underline(let hex): coordinator?.addAnnotation(kind: .underline, colorHex: hex)
        case .copy: copyToPasteboard(Self.clean(text)); clearSelection()
        case .peek: coordinator?.peekSelection()
        default: onAction?(action, Self.clean(text), page)
        }
    }

    /// PDF 复制出来的文本常有断行和连字符
    static func clean(_ s: String) -> String {
        var t = s.replacingOccurrences(of: "-\n", with: "")
        t = t.replacingOccurrences(of: "\r", with: "\n")
        t = t.replacingOccurrences(of: #"(?<![.!?:。！？])\n(?!\n)"#, with: " ", options: .regularExpression)
        return t.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: 搜索（逐页进行，结果逐步出现，长文档不会卡住界面）

    /// 从正在看的位置往后找，找完再从头找到这里；跨行、断词、连写字母都能匹配（见 TextFind）
    func search(_ text: String) {
        searchText = text
        // 视图还没准备好（刚切换模式、文档还在解析）：装好后再查
        guard let v = view, let doc = v.document, !isLoading else { pendingSearch = text; return }
        pendingSearch = nil
        searchTask?.cancel()
        searchTask = nil
        searchResults = []
        searchIndex = 0
        searching = false
        coordinator?.refreshHighlights()
        guard let regex = TextFind.regex(text), doc.pageCount > 0 else { return }
        searching = true
        let start = min(max(0, scrollPosition?.page ?? pageIndex), doc.pageCount - 1)
        let offset = scrollPosition?.offset ?? 0
        searchTask = Task { [weak self] in
            var found: [SearchHit] = []
            var shown: SearchHit?
            var flushed = 0
            var last = ProcessInfo.processInfo.systemUptime
            for i in Array(start..<doc.pageCount) + Array(0..<start) {
                guard let self, !Task.isCancelled, let page = doc.page(at: i) else { return }
                for r in TextFind.ranges(regex, in: self.foldedText(i, page)) {
                    guard let sel = page.selection(for: r) else { continue }
                    sel.color = NSColor.systemYellow.withAlphaComponent(0.5)
                    found.append(SearchHit(page: i, location: r.location, selection: sel))
                }
                if shown == nil, !found.isEmpty {
                    // 这一页已经翻过去的部分不算“下一处”，除非后面都没有
                    let box = page.bounds(for: .cropBox)
                    let top = box.maxY - offset * box.height
                    shown = i == start ? found.first { $0.selection.bounds(for: page).minY < top } : found.first { $0.page == i }
                    if let shown { self.publish(found, showing: shown); flushed = found.count }
                }
                let now = ProcessInfo.processInfo.systemUptime
                if now - last > 0.012 {
                    if found.count > flushed + 40, let shown { self.publish(found, showing: shown, scroll: false); flushed = found.count }
                    await Task.yield()
                    last = ProcessInfo.processInfo.systemUptime
                }
                if found.count >= 3000 { break }
            }
            guard let self, !Task.isCancelled else { return }
            self.searching = false
            if let shown { self.publish(found, showing: shown, scroll: false) } else if let first = found.first { self.publish(found, showing: first) }
        }
    }

    private struct SearchHit {
        var page: Int
        var location: Int
        var selection: PDFSelection
    }

    /// 每页折叠后的文字（同一份文档再次查找时直接用）
    private func foldedText(_ i: Int, _ page: PDFPage) -> String {
        if let t = pageTexts[i] { return t }
        let t = TextFind.fold(page.string ?? "")
        pageTexts[i] = t
        return t
    }

    /// 更新结果列表（按位置排序），保持当前显示的那一处
    private func publish(_ hits: [SearchHit], showing: SearchHit, scroll: Bool = true) {
        let current = searchResults.indices.contains(searchIndex) ? searchResults[searchIndex] : showing.selection
        let sorted = hits.sorted { ($0.page, $0.location) < ($1.page, $1.location) }
        searchResults = sorted.map(\.selection)
        searchIndex = sorted.firstIndex { $0.selection === current } ?? sorted.firstIndex { $0.selection === showing.selection } ?? 0
        coordinator?.refreshHighlights()
        if scroll { showSearchResult() }
    }

    func clearSearch() {
        pendingSearch = nil
        searchTask?.cancel()
        searchTask = nil
        searchText = ""
        searchResults = []
        searchIndex = 0
        searching = false
        coordinator?.refreshHighlights()
    }

    func nextResult(_ delta: Int) {
        guard !searchResults.isEmpty else { return }
        searchIndex = (searchIndex + delta + searchResults.count) % searchResults.count
        showSearchResult()
    }

    private func showSearchResult() {
        guard let v = view, searchIndex < searchResults.count else { return }
        let sel = searchResults[searchIndex]
        v.setCurrentSelection(sel, animate: true)
        v.go(to: sel)
        coordinator?.synchronizeFromViewport()
    }
}

/// 自定义 PDFView：右键菜单、标注点击、键盘翻页、链接悬停预览
final class ReaderPDFView: PDFView {
    weak var coordinator: PDFKitView.Coordinator?
    private var downPoint: NSPoint?
    private var handledClick = false
    private var hoverArea: NSTrackingArea?
    private let linkPreview = LinkPreviewPresenter()

    override func layout() {
        super.layout()
        coordinator?.prepareViewport()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        coordinator?.prepareViewport()
        if hoverArea == nil {
            let area = NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self)
            addTrackingArea(area)
            hoverArea = area
        }
        if window == nil { linkPreview.close() }
    }

    override func mouseDown(with event: NSEvent) {
        linkPreview.close()
        downPoint = event.locationInWindow
        handledClick = false
        if let c = coordinator?.controller, c.selectionAnchor != nil { c.selectionAnchor = nil }
        super.mouseDown(with: event)
        // PDFView 可能在 mouseDown 内部完成整个拖拽跟踪；若此时鼠标已松开，在这里处理单击
        if NSEvent.pressedMouseButtons & 1 == 0 { handleClick(event); coordinator?.selectionFinished() }
    }

    override func mouseUp(with event: NSEvent) {
        super.mouseUp(with: event)
        handleClick(event)
        coordinator?.selectionFinished()
    }

    // MARK: 键盘：空格 / ⇧空格 翻页，J / K 小步滚动

    override func keyDown(with event: NSEvent) {
        let mods = event.modifierFlags.intersection([.command, .control, .option])
        guard mods.isEmpty, let chars = event.charactersIgnoringModifiers?.lowercased() else { return super.keyDown(with: event) }
        // 刚选中文字（工具条还在）时，单键直接执行：1–5 高亮，U 下划线，T 翻译，E 解释，A 提问，N 笔记，V 看译文
        if let c = coordinator?.controller, c.selectionAnchor != nil, currentSelection?.string?.isEmpty == false {
            if event.keyCode == 53 { c.clearSelection(); return }
            if let action = SelectionBar.action(for: chars, canPeek: c.canPeek) { c.apply(action); return }
        }
        switch chars {
        case " ": scrollContent(pages: event.modifierFlags.contains(.shift) ? -1 : 1)
        case "j": scrollContent(points: 80)
        case "k": scrollContent(points: -80)
        default: super.keyDown(with: event)
        }
    }

    /// 按屏翻页（留一点重叠，方便接着读）
    func scrollContent(pages: CGFloat) {
        guard let clip = documentView?.enclosingScrollView?.contentView else { return }
        scrollContent(points: pages * max(40, clip.bounds.height - 48))
    }

    /// 正数向下滚动
    func scrollContent(points dy: CGFloat) {
        guard let clip = documentView?.enclosingScrollView?.contentView else { return }
        var origin = clip.bounds.origin
        origin.y += clip.isFlipped ? dy : -dy
        let target = clip.constrainBoundsRect(NSRect(origin: origin, size: clip.bounds.size)).origin
        clip.scroll(to: target)
        clip.enclosingScrollView?.reflectScrolledClipView(clip)
        coordinator?.synchronizeFromViewport()
    }

    // MARK: 链接悬停预览（引用、图表、公式）

    override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        guard event.modifierFlags.intersection([.command, .option, .control]).isEmpty else { return }
        let pt = convert(event.locationInWindow, from: nil)
        if let page = page(for: pt, nearest: false) {
            let pp = convert(pt, to: page)
            if let ann = page.annotation(at: pp), let dest = Self.internalDestination(ann) {
                linkPreview.hover(annotation: ann, destination: dest, rect: convert(ann.bounds, from: page), in: self,
                                  citations: coordinator?.controller.citations) { [weak self] in
                    self?.coordinator?.controller.go(to: dest)
                }
                return
            }
            coordinator?.hover(page: page, point: pp)
        } else {
            coordinator?.hover(page: nil, point: .zero)
        }
        linkPreview.leftLink()
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        linkPreview.leftLink()
        coordinator?.hover(page: nil, point: .zero)
    }

    override func scrollWheel(with event: NSEvent) {
        linkPreview.close()
        super.scrollWheel(with: event)
    }

    /// 指向本文档内某处的链接（外部网址不预览）
    static func internalDestination(_ ann: PDFAnnotation) -> PDFDestination? {
        guard let type = ann.type, type == "Link" || type == "/Link" else { return nil }
        let dest = ann.destination ?? (ann.action as? PDFActionGoTo)?.destination
        guard let dest, dest.page != nil else { return nil }
        return dest
    }

    /// 单击高亮：弹出颜色 / 批注 / 删除菜单；对照模式下单击正文定位另一侧的对应段落
    private func handleClick(_ event: NSEvent) {
        guard !handledClick, let d = downPoint, event.clickCount <= 1 else { return }
        handledClick = true
        downPoint = nil
        let p = event.locationInWindow
        guard hypot(d.x - p.x, d.y - p.y) < 4 else { return }
        if let s = currentSelection?.string, !s.isEmpty { return }
        guard let coord = coordinator else { return }
        let pt = convert(p, from: nil)
        guard let page = page(for: pt, nearest: false) else { return }
        let pp = convert(pt, to: page)
        if let ann = page.annotation(at: pp) {
            if let id = coord.annotationID(for: ann) {
                let menu = coord.annotationMenu(id)
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    menu.popUp(positioning: nil, at: pt, in: self)
                }
                return
            }
            if Self.internalDestination(ann) != nil || ann.url != nil || ann.action != nil { return }
        }
        // ⌥ 点击：就地看这一段的译文 / 原文
        if event.modifierFlags.contains(.option) {
            coord.peek(page: page, point: pp)
            return
        }
        coord.locateCounterpart(page: page, point: pp)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let base = super.menu(for: event) ?? NSMenu()
        guard let coord = coordinator else { return base }
        let pt = convert(event.locationInWindow, from: nil)
        if let page = page(for: pt, nearest: false) {
            let pp = convert(pt, to: page)
            if let ann = page.annotation(at: pp), let id = coord.annotationID(for: ann) {
                return coord.annotationMenu(id)
            }
        }
        if let sel = currentSelection, let s = sel.string, !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let menu = NSMenu()
            for item in coord.selectionMenuItems() { menu.addItem(item) }
            menu.addItem(.separator())
            for item in base.items { base.removeItem(item); menu.addItem(item) }
            return menu
        }
        if let page = page(for: pt, nearest: false), coord.unit(page: page, point: convert(pt, to: page)) != nil {
            let pp = convert(pt, to: page)
            base.insertItem(ClosureMenuItem(title: coord.peekTitle, symbol: "text.bubble") { [weak coord] in coord?.peek(page: page, point: pp) }, at: 0)
            base.insertItem(.separator(), at: 1)
        }
        return base
    }
}

/// PDF 目录中的一项
struct PDFOutlineNode: Identifiable {
    let id: Int
    let title: String
    let page: Int
    let destination: PDFDestination?
    var children: [PDFOutlineNode]?

    @MainActor
    static func build(_ doc: PDFDocument) -> [PDFOutlineNode] {
        guard let root = doc.outlineRoot else { return [] }
        var counter = 0
        func walk(_ node: PDFOutline, depth: Int) -> [PDFOutlineNode] {
            var out: [PDFOutlineNode] = []
            for i in 0..<node.numberOfChildren {
                guard let c = node.child(at: i) else { continue }
                counter += 1
                let dest = c.destination ?? (c.action as? PDFActionGoTo)?.destination
                let page = dest?.page.map { doc.index(for: $0) } ?? -1
                let kids = depth < 4 ? walk(c, depth: depth + 1) : []
                let title = (c.label ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                out.append(PDFOutlineNode(id: counter, title: title.isEmpty ? "（无标题）" : title, page: page,
                                          destination: dest, children: kids.isEmpty ? nil : kids))
            }
            return out
        }
        return walk(root, depth: 0)
    }
}

/// 鼠标停在内部链接上时，弹出目标位置的预览图
@MainActor
final class LinkPreviewPresenter: NSObject, NSPopoverDelegate {
    private var popover: NSPopover?
    private var shownFor: ObjectIdentifier?
    private var pendingFor: ObjectIdentifier?
    private var pending: DispatchWorkItem?
    private var closing: DispatchWorkItem?

    func hover(annotation: PDFAnnotation, destination: PDFDestination, rect: NSRect, in view: NSView, citations: CitationActions?, onClick: @escaping () -> Void) {
        let key = ObjectIdentifier(annotation)
        closing?.cancel()
        closing = nil
        if shownFor == key || pendingFor == key { return }
        pending?.cancel()
        pendingFor = key
        let work = DispatchWorkItem { [weak self, weak view] in
            guard let self, let view, view.window != nil else { return }
            self.pendingFor = nil
            self.show(key: key, annotation: annotation, destination: destination, rect: rect, in: view, citations: citations, onClick: onClick)
        }
        pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: work)
    }

    /// 鼠标离开链接：稍等一下再关，给用户把鼠标移进预览窗的时间
    func leftLink() {
        pending?.cancel()
        pending = nil
        pendingFor = nil
        guard popover != nil, closing == nil else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.closing = nil
            if let w = self.popover?.contentViewController?.view.window, w.frame.contains(NSEvent.mouseLocation) { return }
            self.close()
        }
        closing = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: work)
    }

    func close() {
        pending?.cancel()
        pending = nil
        pendingFor = nil
        closing?.cancel()
        closing = nil
        popover?.close()
        popover = nil
        shownFor = nil
    }

    private func show(key: ObjectIdentifier, annotation: PDFAnnotation, destination: PDFDestination, rect: NSRect, in view: NSView,
                      citations: CitationActions?, onClick: @escaping () -> Void) {
        let content: NSView
        let size: NSSize
        if let citations, let entry = PDFReferences.entry(for: annotation, destination: destination) {
            // 引用：直接显示被引的那条文献，可以打开或加入文献库
            let card = CitationCardHost(entry: entry, actions: citations, onJump: { [weak self] in
                self?.close()
                onClick()
            }, onClose: { [weak self] in self?.close() })
            card.onExit = { [weak self] in self?.close() }
            size = card.fittingSize
            content = card
        } else {
            guard let (image, imageSize) = Self.render(destination) else { return }
            let preview = PreviewImageView(image: image) { [weak self] in
                self?.close()
                onClick()
            }
            preview.onExit = { [weak self] in self?.close() }
            size = imageSize
            content = preview
        }
        popover?.close()
        let vc = NSViewController()
        vc.view = content
        let pop = NSPopover()
        pop.behavior = .semitransient
        pop.animates = false
        pop.contentViewController = vc
        pop.contentSize = size
        pop.delegate = self
        pop.show(relativeTo: rect, of: view, preferredEdge: .minY)
        popover = pop
        shownFor = key
    }

    nonisolated func popoverDidClose(_ notification: Notification) {
        MainActor.assumeIsolated {
            if (notification.object as? NSPopover) === popover { popover = nil; shownFor = nil }
        }
    }

    /// 渲染链接目标附近的区域：双栏论文只取目标所在的那一栏，并裁掉页边空白
    static func render(_ dest: PDFDestination) -> (NSImage, NSSize)? {
        guard let page = dest.page else { return nil }
        let box = page.bounds(for: .cropBox)
        guard box.width > 0, box.height > 0 else { return nil }
        let unspecified = CGFloat(kPDFDestinationUnspecifiedValue)
        var top = dest.point.y
        if !top.isFinite || top == unspecified || top > box.maxY + 1 || top < box.minY { top = box.maxY }
        top = min(box.maxY, top + 8)
        var x0 = box.minX, x1 = box.maxX
        // 页面中线附近几乎没有文字 → 双栏排版
        let probe = CGRect(x: box.midX - 4, y: box.minY + box.height * 0.15, width: 8, height: box.height * 0.7)
        let middle = page.selection(for: probe)?.string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if middle.count < 12 {
            let px = dest.point.x
            if px.isFinite && px != unspecified && px > box.midX - 12 { x0 = box.midX - 4 } else { x1 = box.midX + 4 }
        }
        let height = min(250, top - box.minY)
        guard height > 20 else { return nil }
        var region = CGRect(x: x0, y: top - height, width: x1 - x0, height: height)
        // 裁到文字范围
        if let textBounds = page.selection(for: region)?.bounds(for: page), textBounds.width > 80 {
            region.origin.x = max(x0, textBounds.minX - 8)
            region.size.width = min(x1, textBounds.maxX + 8) - region.origin.x
        }
        let scale = min(1.7, 500 / max(region.width, 1))
        let size = NSSize(width: (region.width * scale).rounded(), height: (region.height * scale).rounded())
        let image = NSImage(size: size, flipped: false) { _ in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
            ctx.setFillColor(NSColor.white.cgColor)
            ctx.fill(CGRect(origin: .zero, size: size))
            ctx.scaleBy(x: scale, y: scale)
            // draw(with:to:) 以裁切框的左下角为原点绘制，这里换算成相对裁切框的坐标
            let local = region.offsetBy(dx: -box.minX, dy: -box.minY)
            ctx.translateBy(x: -local.minX, y: -local.minY)
            ctx.clip(to: local)
            page.draw(with: .cropBox, to: ctx)
            // 左侧标出目标所在的行
            ctx.setFillColor(NSColor.controlAccentColor.withAlphaComponent(0.85).cgColor)
            ctx.fill(CGRect(x: local.minX + 1, y: top - box.minY - 20, width: 2.5 / scale, height: 14))
            return true
        }
        return (image, size)
    }
}

/// 预览图：点击跳转，鼠标移出关闭
final class PreviewImageView: NSView {
    private let image: NSImage
    private let onClick: () -> Void
    var onExit: (() -> Void)?

    init(image: NSImage, onClick: @escaping () -> Void) {
        self.image = image
        self.onClick = onClick
        super.init(frame: NSRect(origin: .zero, size: image.size))
        toolTip = "点击跳转到这里（跳转后可按 ⌘[ 返回）"
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }
    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) { image.draw(in: bounds) }
    override func mouseUp(with event: NSEvent) { onClick() }
    override func mouseExited(with event: NSEvent) { onExit?() }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }
}

struct PDFKitView: NSViewRepresentable {
    let url: URL
    let reloadToken: String
    let controller: PDFController
    let store: AnnotationStore
    let annotationRevision: Int
    /// 打开时恢复到的位置（页码 + 页内比例）
    var initialPosition: PDFScrollPosition
    var theme: PDFTheme
    var scrollPeer: PDFController?
    /// 对照模式中的另一侧（点击段落定位用，与是否同步滚动无关）
    var counterpart: PDFController?
    var supplementaryPDFs: [URL] = []
    /// 这份是译文（否则是原文）
    var translated = false

    func makeCoordinator() -> Coordinator { Coordinator(controller: controller, store: store) }

    func makeNSView(context: Context) -> ReaderPDFView {
        let v = ReaderPDFView()
        v.unregisterDraggedTypes()
        v.coordinator = context.coordinator
        controller.layout = counterpart == nil ? .single : .split
        v.autoScales = controller.savedScale == nil
        v.displayMode = .singlePageContinuous
        v.displayDirection = .vertical
        v.displaysPageBreaks = true
        v.pageBreakMargins = NSEdgeInsets(top: 8, left: 8, bottom: 8, right: 8)
        v.backgroundColor = Palette.around
        v.interpolationQuality = .high
        context.coordinator.view = v
        context.coordinator.isTranslated = translated
        controller.view = v
        controller.coordinator = context.coordinator
        context.coordinator.scrollPeer = scrollPeer
        context.coordinator.counterpart = counterpart
        context.coordinator.observe()
        context.coordinator.load(url: url, token: reloadToken, initialPosition: initialPosition, supplements: supplementaryPDFs)
        context.coordinator.setTheme(theme)
        // 通知缩略图侧栏重新绑定（推迟到本次界面更新之后）
        DispatchQueue.main.async { [controller] in controller.viewRevision += 1 }
        return v
    }

    func updateNSView(_ v: ReaderPDFView, context: Context) {
        let c = context.coordinator
        c.scrollPeer = scrollPeer
        c.counterpart = counterpart
        if c.loadedToken != reloadToken {
            c.load(url: url, token: reloadToken, initialPosition: initialPosition, supplements: supplementaryPDFs)
        }
        if c.appliedRevision != annotationRevision { c.applyAnnotations() }
        c.setTheme(theme)
    }

    static func dismantleNSView(_ v: ReaderPDFView, coordinator: Coordinator) {
        coordinator.stopObserving()
    }

    @MainActor
    final class Coordinator: NSObject {
        let controller: PDFController
        let store: AnnotationStore
        weak var view: ReaderPDFView?
        weak var scrollPeer: PDFController? {
            didSet {
                guard oldValue !== scrollPeer else { return }
                needsAlignment = scrollPeer != nil
                alignWhenReady()
            }
        }
        weak var counterpart: PDFController?
        var loadedToken = ""
        var appliedRevision = -1
        private var rendered: [String: [PDFAnnotation]] = [:]
        private var lookup: [ObjectIdentifier: String] = [:]
        private var observers: [NSObjectProtocol] = []
        private var theme: PDFTheme = .original
        private var isLoading = false
        private var isApplyingScroll = false
        private var needsAlignment = false
        private var pendingPosition: PDFScrollPosition?
        private weak var observedClip: NSClipView?
        private var viewportObservers: [NSObjectProtocol] = []

        init(controller: PDFController, store: AnnotationStore) {
            self.controller = controller
            self.store = store
        }

        /// 加载序号：文件在加载过程中又变了时，丢弃过期的结果
        private var loadGeneration = 0

        func load(url: URL, token: String, initialPosition: PDFScrollPosition, supplements: [URL] = []) {
            loadedToken = token
            guard view != nil else { return }
            let position = controller.scrollPosition ?? initialPosition
            // 同一个文件（例如切换阅读模式后回来）：直接复用已解析的文档
            if let cached = controller.cachedDocument, cached.token == token {
                install(cached.doc, position: position, reused: true)
                return
            }
            isLoading = true
            controller.isLoading = true
            loadGeneration += 1
            let generation = loadGeneration
            // 解析 PDF（尤其是合并补充材料）放到后台，不阻塞界面
            Task.detached(priority: .userInitiated) {
                let doc = supplements.isEmpty ? PDFDocument(url: url) :
                    (try? PaperPDF.document(at: url, appending: supplements)) ?? PDFDocument(url: url)
                let box = UncheckedBox(doc)
                await MainActor.run { [weak self] in
                    guard let self, self.loadGeneration == generation, self.loadedToken == token else { return }
                    self.install(box.value, position: position, reused: false)
                }
            }
        }

        private func install(_ doc: PDFDocument?, position: PDFScrollPosition, reused: Bool) {
            guard let v = view else { return }
            isLoading = true
            // 复用文档时，接管上一次加到它上面的标注，applyAnnotations 会先移除再重新添加
            rendered = reused ? controller.cachedRendered : [:]
            lookup = [:]
            lastGeometry = nil
            for (id, anns) in rendered { for a in anns { lookup[ObjectIdentifier(a)] = id } }
            v.document = doc
            if reused {
                if !controller.searchResults.isEmpty { refreshHighlights() }
            } else {
                // 换了文档：段落位置、悬停和定位的高亮都属于旧文档；查找结果作废，装好后重新查一次
                paragraphLines = [:]
                hoverUnit = nil
                hoverArea = nil
                hoverSelections = []
                flashSelections = []
                controller.pageTexts = [:]
                if !controller.searchText.isEmpty { controller.pendingSearch = controller.searchText }
            }
            if let z = controller.savedScale {
                v.autoScales = false
                v.scaleFactor = min(v.maxScaleFactor, max(v.minScaleFactor, z))
            }
            applyTheme()
            if let doc { controller.cachedDocument = (loadedToken, doc) } else { controller.cachedDocument = nil }
            if !reused || controller.outline.isEmpty { controller.outline = doc.map(PDFOutlineNode.build) ?? [] }
            updateHistory()
            let count = doc?.pageCount ?? 0
            controller.pageCount = count
            if count > 0 {
                var target = position
                // 有待执行的跳转（例如从笔记、标注列表跳过来）：直接定位到那里，而不是恢复上次的位置
                if let jump = controller.pendingJump, let doc, let jp = doc.page(at: min(max(0, jump.page), count - 1)) {
                    controller.pendingJump = nil
                    var offset: CGFloat = 0
                    if let r = jump.rect {
                        let box = jp.bounds(for: .cropBox)
                        if box.height > 0 { offset = min(1, max(0, (box.maxY - r.maxY - 40) / box.height)) }
                    }
                    target = PDFScrollPosition(page: doc.index(for: jp), offset: offset)
                    controller.userMoved = true
                }
                let page = min(max(0, target.page), count - 1)
                pendingPosition = PDFScrollPosition(page: page, offset: page == target.page ? target.offset : 0)
                controller.pageIndex = page
            } else {
                pendingPosition = nil
            }
            applyAnnotations()
            isLoading = false
            controller.isLoading = false
            prepareViewport()
            if let pieces = controller.pendingReveal {
                controller.pendingReveal = nil
                DispatchQueue.main.async { [weak self] in self?.flash(pieces) }
            }
            if let text = controller.pendingSearch, doc != nil {
                DispatchQueue.main.async { [weak self] in self?.controller.search(text) }
            }
        }

        func observe() {
            guard let v = view else { return }
            let nc = NotificationCenter.default
            observers.append(nc.addObserver(forName: .PDFViewSelectionChanged, object: v, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, let v = self.view else { return }
                    let s = v.currentSelection?.string ?? ""
                    if s != self.controller.selectedText { self.controller.selectedText = s }
                    if s.isEmpty {
                        self.lastFinishedSelection = ""
                        if self.controller.selectionAnchor != nil { self.controller.selectionAnchor = nil }
                    }
                }
            })
            // 触控板捏合缩放也要记住（只有用户手动缩放时 autoScales 才会变成 false）
            observers.append(nc.addObserver(forName: .PDFViewScaleChanged, object: v, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, let v = self.view, !v.autoScales, !self.isLoading, v.window != nil, v.document != nil,
                          self.controller.coordinator === self else { return }
                    self.controller.savedScale = v.scaleFactor
                }
            })
            observers.append(nc.addObserver(forName: .PDFViewChangedHistory, object: v, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.updateHistory()
                    // PDFView 自己完成的跳转（点链接、点缩略图）也要让对照的另一侧跟上
                    DispatchQueue.main.async { MainActor.assumeIsolated { self?.synchronizeFromViewport() } }
                }
            })
        }

        private func updateHistory() {
            guard let v = view, controller.coordinator === self else { return }
            if controller.canGoBack != v.canGoBack { controller.canGoBack = v.canGoBack }
            if controller.canGoForward != v.canGoForward { controller.canGoForward = v.canGoForward }
        }

        // MARK: 选择

        private var lastFinishedSelection = ""

        /// 鼠标松开时：若完成了一次新的选择，通知上层（“选中即翻译”）
        func selectionFinished() {
            guard let v = view, let sel = v.currentSelection,
                  let raw = sel.string?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return }
            controller.updateSelectionAnchor()
            guard raw != lastFinishedSelection else { return }
            lastFinishedSelection = raw
            let page = sel.pages.first.flatMap { v.document?.index(for: $0) } ?? controller.pageIndex
            controller.onSelectionFinished?(PDFController.clean(raw), page)
        }

        // MARK: 对照定位

        /// 对照模式下单击正文：在另一侧高亮对应段落的开头，并滚动到能看见的位置
        func locateCounterpart(page: PDFPage, point: CGPoint) {
            if controller.clickToLocate, let peer = counterpart?.coordinator, let unit = unit(page: page, point: point),
               let pieces = peer.controller.paragraphs?.pieces[unit], !pieces.isEmpty {
                peer.flash(pieces)
                return
            }
            guard controller.clickToLocate, let alignment = controller.alignment, alignment.isUsable,
                  let doc = view?.document, let peer = counterpart?.coordinator, let peerView = peer.view,
                  let peerDoc = peerView.document else { return }
            let box = page.bounds(for: .cropBox)
            guard box.height > 0, box.width > 0 else { return }
            let offset = Double(min(1, max(0, (box.maxY - point.y) / box.height)))
            let x = Double(min(1, max(0, (point.x - box.minX) / box.width)))
            guard let anchor = alignment.anchor(containingPage: doc.index(for: page), offset: offset, x: x, side: controller.alignmentSide) else { return }
            let target = anchor.spot(controller.alignmentSide == .a ? .b : .a)
            guard let targetPage = peerDoc.page(at: target.page),
                  let sel = targetPage.selection(for: NSRange(location: target.location, length: max(1, target.length))) else { return }
            sel.extendForLineBoundaries()
            sel.color = NSColor.controlAccentColor.withAlphaComponent(0.35)
            peer.flash(sel, at: PDFScrollPosition(page: target.page, offset: CGFloat(max(0, target.offset - 0.06))))
        }

        private var flashToken = 0
        private var flashSelections: [PDFSelection] = []
        private var hoverSelections: [PDFSelection] = []

        /// PDFView 只有一组高亮：查找结果、点击定位、鼠标悬停的段落合在一起设置
        func refreshHighlights() {
            let list = controller.searchResults + hoverSelections + flashSelections
            view?.highlightedSelections = list.isEmpty ? nil : list
        }

        /// 临时高亮一段文字（不影响查找结果的高亮）
        func flash(_ sel: PDFSelection, at position: PDFScrollPosition) { flash([sel], at: position) }

        private func flash(_ sels: [PDFSelection], at position: PDFScrollPosition) {
            guard let v = view, let clip = observedClip, let first = sels.first else { return }
            let isVisible: Bool = {
                guard let page = first.pages.first else { return false }
                let r = clip.convert(v.convert(first.bounds(for: page), from: page), from: v)
                // 整段很高时，只要开头看得见就不滚动
                let head = clip.isFlipped ? CGRect(x: r.minX, y: r.minY, width: r.width, height: min(40, r.height))
                    : CGRect(x: r.minX, y: r.maxY - min(40, r.height), width: r.width, height: min(40, r.height))
                return clip.bounds.insetBy(dx: 0, dy: 20).intersects(head)
            }()
            if !isVisible { _ = scroll(to: position, in: clip, view: v) }
            flashSelections = sels
            refreshHighlights()
            flashToken += 1
            let token = flashToken
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, self.flashToken == token else { return }
                    self.flashSelections = []
                    self.refreshHighlights()
                }
            }
        }

        private func selections(_ pieces: [ParagraphMap.Piece], color: NSColor) -> [PDFSelection] {
            guard let doc = view?.document else { return [] }
            return pieces.compactMap { p in
                guard let page = doc.page(at: p.page), let sel = page.selection(for: NSRange(location: p.location, length: max(1, p.length))) else { return nil }
                sel.color = color
                return sel
            }
        }

        /// 高亮一整段（或一句话），看不见时滚动过去
        func flash(_ pieces: [ParagraphMap.Piece]) {
            let sels = selections(pieces, color: NSColor.controlAccentColor.withAlphaComponent(0.32))
            guard let first = sels.first, let page = first.pages.first, let doc = view?.document else { return }
            let box = page.bounds(for: .cropBox)
            guard box.height > 0 else { return }
            let top = (box.maxY - first.bounds(for: page).maxY) / box.height
            flash(sels, at: PDFScrollPosition(page: doc.index(for: page), offset: min(1, max(0, top - 0.08))))
            controller.userMoved = true
        }

        // MARK: 段落：悬停联动、看译文

        /// 页面上某一点属于哪一段
        func unit(page: PDFPage, point: CGPoint) -> Int? {
            guard let map = controller.paragraphs, let doc = view?.document else { return nil }
            let i = doc.index(for: page)
            guard i != NSNotFound else { return nil }
            if let l = paragraphLines[i] { return l.unit(at: point) }
            let l = map.lines(on: page, index: i)
            paragraphLines[i] = l
            return l.unit(at: point)
        }

        /// 看过的页面上各段落的位置；段落地图或文档换了就清空
        fileprivate var paragraphLines: [Int: ParagraphLines] = [:]

        private var hoverUnit: Int?
        private var hoverArea: (page: PDFPage, rect: CGRect)?

        /// 对照模式：鼠标所在的段落，两侧一起淡淡地标出来
        func hover(page: PDFPage?, point: CGPoint) {
            guard controller.hoverParagraph, let peer = counterpart?.coordinator, peer.controller.paragraphs != nil else {
                if hoverUnit != nil { setHover(nil); counterpart?.coordinator?.setHover(nil) }
                return
            }
            var found: Int?
            if let page {
                found = unit(page: page, point: point)
                // 停在行距、词间空白处：还算这一段，避免闪烁
                if found == nil, let area = hoverArea, area.page === page, area.rect.contains(point) { found = hoverUnit }
            }
            guard found != hoverUnit else { return }
            setHover(found)
            peer.setHover(found)
        }

        func setHover(_ unit: Int?) {
            hoverUnit = unit
            hoverArea = nil
            hoverSelections = unit.flatMap { controller.paragraphs?.pieces[$0] }.map { selections($0, color: NSColor.controlAccentColor.withAlphaComponent(0.13)) } ?? []
            if let first = hoverSelections.first, let page = first.pages.first { hoverArea = (page, first.bounds(for: page).insetBy(dx: -4, dy: -4)) }
            refreshHighlights()
        }

        /// 这份 PDF 是原文还是译文（决定小窗里显示哪一种）
        var isTranslated = false
        var peekTitle: String { isTranslated ? "看这一段的原文" : "看这一段的译文" }

        /// 在段落旁边弹出它的译文 / 原文
        func peek(page: PDFPage, point: CGPoint) {
            showPeek(unit(page: page, point: point), near: CGRect(x: point.x - 2, y: point.y - 8, width: 4, height: 16), on: page)
        }

        func peekSelection() {
            guard let v = view, let sel = v.currentSelection, let page = sel.pages.first else { return }
            // 从选区开头往后，第一个认得出的段落（开头可能是标题、公式）
            var found: Int?
            outer: for line in sel.selectionsByLine().prefix(12) where line.pages.first === page {
                let b = line.bounds(for: page)
                for dx in stride(from: CGFloat(2), through: max(2, b.width), by: max(4, b.width / 12)) {
                    found = unit(page: page, point: CGPoint(x: b.minX + dx, y: b.midY))
                    if found != nil { break outer }
                }
            }
            showPeek(found, near: sel.bounds(for: page), on: page)
        }

        private func showPeek(_ unit: Int?, near rect: CGRect, on page: PDFPage) {
            guard controller.canPeek, let v = view else { return }
            if controller.selectionAnchor != nil { controller.selectionAnchor = nil }
            controller.onPeek?(unit, v.convert(rect, from: page).intersection(v.bounds.insetBy(dx: 4, dy: 4)))
        }

        func stopObserving() {
            for o in observers { NotificationCenter.default.removeObserver(o) }
            observers = []
            stopObservingViewport()
            if controller.coordinator === self {
                controller.coordinator = nil
                controller.view = nil
            }
        }

        // MARK: 连续滚动

        func prepareViewport() {
            guard !isLoading, !isApplyingScroll, controller.coordinator === self,
                  let v = view, v.window != nil, let documentView = v.documentView,
                  let scrollView = documentView.enclosingScrollView, scrollView.contentView.bounds.height > 0 else { return }
            let clip = scrollView.contentView

            if observedClip !== clip {
                stopObservingViewport()
                observedClip = clip
                clip.postsBoundsChangedNotifications = true
                let nc = NotificationCenter.default
                documentView.postsFrameChangedNotifications = true
                viewportObservers = [
                    nc.addObserver(forName: NSView.boundsDidChangeNotification, object: clip, queue: .main) { [weak self] _ in
                        MainActor.assumeIsolated { self?.recordViewport() }
                    },
                    // 重新缩放时文档视图变大变小，但滚动原点不变、不会有 bounds 通知；这里补上，以便保持阅读位置
                    nc.addObserver(forName: NSView.frameDidChangeNotification, object: documentView, queue: .main) { [weak self] _ in
                        MainActor.assumeIsolated { self?.recordViewport() }
                    },
                    nc.addObserver(forName: NSScrollView.didLiveScrollNotification, object: scrollView, queue: .main) { [weak self] _ in
                        MainActor.assumeIsolated { self?.synchronizeFromViewport() }
                    },
                ]
            }

            if let position = pendingPosition, scroll(to: position, in: clip, view: v) {
                pendingPosition = nil
                if scrollPeer == nil { controller.lastReadingUse = ProcessInfo.processInfo.systemUptime }
                alignWhenReady()
            }
        }

        private func stopObservingViewport() {
            for observer in viewportObservers { NotificationCenter.default.removeObserver(observer) }
            viewportObservers = []
            observedClip = nil
        }

        private func alignWhenReady() {
            guard let peer = scrollPeer?.coordinator, peer.scrollPeer === controller,
                  needsAlignment || peer.needsAlignment,
                  pendingPosition == nil, peer.pendingPosition == nil,
                  let position = controller.scrollPosition, let peerPosition = peer.controller.scrollPosition,
                  observedClip != nil, peer.observedClip != nil else { return }

            needsAlignment = false
            peer.needsAlignment = false
            if controller.lastReadingUse > peer.controller.lastReadingUse {
                peer.follow(position, sourceCount: controller.pageCount)
            } else {
                follow(peerPosition, sourceCount: peer.controller.pageCount)
            }
        }

        /// 段落对齐结果到达后，让跟随的一侧重新对齐一次
        func realign() {
            needsAlignment = true
            alignWhenReady()
        }

        /// 上次记录位置时的缩放比例与视图宽度
        private var lastGeometry: (scale: CGFloat, width: CGFloat)?
        /// 排版变化期间要保持的阅读位置，以及保持到什么时候
        private var heldPosition: PDFScrollPosition?
        private var holdUntil: TimeInterval = 0
        private var holdGeneration = 0

        private func recordViewport() {
            if controller.assistSelection != nil { controller.updateAssistAnchor() }
            if controller.selectionAnchor != nil { controller.updateSelectionAnchor() }
            guard !isLoading, !isApplyingScroll, pendingPosition == nil, controller.coordinator === self,
                  let clip = observedClip, let v = view else { return }
            let now = ProcessInfo.processInfo.systemUptime
            let geometry = (scale: v.scaleFactor, width: v.bounds.width)
            if let last = lastGeometry, let position = controller.scrollPosition,
               abs(last.scale - geometry.scale) > 0.0001 || abs(last.width - geometry.width) > 0.5 {
                // 缩放或宽度变了（显示/隐藏侧栏、调整分栏、缩放）：这时的位置变化是排版造成的。
                // PDFKit 会分几步重新排版，在一小段时间内一直保持原来的阅读位置，最后再校正一次
                if heldPosition == nil || now > holdUntil { heldPosition = position }
                holdUntil = now + 0.5
                _ = scroll(to: heldPosition!, in: clip, view: v)
                scheduleHoldRelease()
                return
            }
            if let held = heldPosition, now < holdUntil {
                _ = scroll(to: held, in: clip, view: v)
                return
            }
            heldPosition = nil
            lastGeometry = geometry
            updateReadingPosition(in: clip, view: v)
        }

        private func scheduleHoldRelease() {
            holdGeneration += 1
            let generation = holdGeneration
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.55) { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, self.holdGeneration == generation, let held = self.heldPosition,
                          let clip = self.observedClip, let v = self.view, !self.isLoading else { return }
                    self.heldPosition = nil
                    _ = self.scroll(to: held, in: clip, view: v)
                }
            }
        }

        func synchronizeFromViewport() {
            guard !isLoading, !isApplyingScroll, pendingPosition == nil, controller.coordinator === self else { return }
            controller.userMoved = true
            // 用户自己滚动：不再保持排版前的位置
            heldPosition = nil
            recordViewport()
            guard let position = controller.scrollPosition else { return }
            controller.lastReadingUse = ProcessInfo.processInfo.systemUptime
            // A bounds change alone can come from a resize or from the other pane following us.
            if let peer = scrollPeer?.coordinator, peer.scrollPeer === controller {
                peer.follow(position, sourceCount: controller.pageCount)
            }
        }

        private func updateReadingPosition(in clip: NSClipView, view: PDFView) {
            guard let position = position(in: clip, view: view), let document = view.document else { return }
            controller.scrollPosition = position
            let center = view.convert(CGPoint(x: clip.bounds.midX, y: clip.bounds.midY), from: clip)
            let page = view.page(for: center, nearest: true).map { document.index(for: $0) } ?? position.page
            if (0..<document.pageCount).contains(page), page != controller.pageIndex {
                controller.pageIndex = page
            }
        }

        private func position(in clip: NSClipView, view: PDFView) -> PDFScrollPosition? {
            let top = clip.isFlipped ? clip.bounds.minY : clip.bounds.maxY
            let point = view.convert(CGPoint(x: clip.bounds.midX, y: top), from: clip)
            guard let document = view.document, let page = view.page(for: point, nearest: true),
                  let rect = pageRect(page, in: clip, view: view) else { return nil }
            let index = document.index(for: page)
            guard (0..<document.pageCount).contains(index) else { return nil }
            let offset = clip.isFlipped ? top - rect.minY : rect.maxY - top
            return PDFScrollPosition(page: index, offset: min(1, max(0, offset / rect.height)))
        }

        private func pageRect(_ page: PDFPage, in clip: NSClipView, view: PDFView) -> CGRect? {
            let rect = clip.convert(view.convert(page.bounds(for: view.displayBox), from: page), from: view)
            return rect.height > 0 && rect.minY.isFinite && rect.maxY.isFinite ? rect : nil
        }

        private func follow(_ position: PDFScrollPosition, sourceCount: Int) {
            guard !isLoading, !isApplyingScroll, pendingPosition == nil, sourceCount > 0, controller.pageCount > 0,
                  let clip = observedClip, let v = view else { return }
            let target: PDFScrollPosition
            if let alignment = controller.alignment, alignment.isUsable {
                // 按段落对齐：把对方的位置映射到本文档（对方是另一侧）
                let from: PDFAlignment.Side = controller.alignmentSide == .a ? .b : .a
                let mapped = alignment.map(Double(position.page) + Double(position.offset), from: from)
                let page = min(controller.pageCount - 1, max(0, Int(mapped)))
                target = PDFScrollPosition(page: page, offset: CGFloat(min(1, max(0, mapped - Double(page)))))
            } else {
                target = position.mapped(from: sourceCount, to: controller.pageCount)
            }
            _ = scroll(to: target, in: clip, view: v)
        }

        private func scroll(to position: PDFScrollPosition, in clip: NSClipView, view: PDFView) -> Bool {
            guard let page = view.document?.page(at: position.page),
                  let rect = pageRect(page, in: clip, view: view) else { return false }
            var proposed = clip.bounds
            let offset = position.offset * rect.height
            proposed.origin.y = clip.isFlipped ? rect.minY + offset : rect.maxY - offset - proposed.height
            let target = clip.constrainBoundsRect(proposed).origin

            // Record the follower's new position without letting its own notifications drive the other pane.
            isApplyingScroll = true
            if abs(target.y - clip.bounds.minY) >= 0.5 {
                clip.scroll(to: target)
                clip.enclosingScrollView?.reflectScrolledClipView(clip)
            }
            updateReadingPosition(in: clip, view: view)
            lastGeometry = (view.scaleFactor, view.bounds.width)
            isApplyingScroll = false
            return true
        }

        func setTheme(_ t: PDFTheme) {
            guard t != theme else { return }
            theme = t
            applyTheme()
        }

        /// 用图层滤镜改变页面颜色，只影响显示。换了文档要重新设置
        private func applyTheme() {
            guard let v = view, let dv = v.documentView else { return }
            guard theme != .original || !dv.contentFilters.isEmpty else { return }
            dv.wantsLayer = true
            dv.layerUsesCoreImageFilters = true
            dv.contentFilters = theme.filters
        }

        // MARK: 标注

        func annotationID(for ann: PDFAnnotation) -> String? { lookup[ObjectIdentifier(ann)] }

        func applyAnnotations() {
            appliedRevision = store.revision
            guard let doc = view?.document else { return }
            // 移除旧的
            for (_, anns) in rendered { for a in anns { a.page?.removeAnnotation(a) } }
            rendered = [:]
            lookup = [:]
            for item in store.items {
                guard let page = doc.page(at: item.page) else { continue }
                var anns: [PDFAnnotation] = []
                let color = NSColor(hex: item.colorHex, alpha: item.kind == .highlight ? 0.45 : 0.95)
                for r in item.rects {
                    let rect = CGRect(x: r.x, y: r.y, width: r.w, height: r.h)
                    let type: PDFAnnotationSubtype = item.kind == .underline ? .underline : (item.kind == .strike ? .strikeOut : .highlight)
                    let a = PDFAnnotation(bounds: rect, forType: type, withProperties: nil)
                    a.color = color
                    if !item.note.isEmpty { a.contents = item.note }
                    page.addAnnotation(a)
                    anns.append(a)
                    lookup[ObjectIdentifier(a)] = item.id
                }
                rendered[item.id] = anns
            }
            controller.cachedRendered = rendered
        }

        func addAnnotation(kind: AnnotationKind, colorHex: String) {
            guard let v = view, let doc = v.document, let sel = v.currentSelection, let text = sel.string, !text.isEmpty else { return }
            var byPage: [Int: [CGRect]] = [:]
            var order: [Int] = []
            for line in sel.selectionsByLine() {
                for page in line.pages {
                    let r = line.bounds(for: page)
                    guard r.width > 0.5, r.height > 0.5 else { continue }
                    let idx = doc.index(for: page)
                    if byPage[idx] == nil { order.append(idx) }
                    byPage[idx, default: []].append(r)
                }
            }
            let clean = PDFController.clean(text)
            // 跨页的选区每页一条，撤销时一起撤销
            store.add(order.map { idx in
                PaperAnnotation(kind: kind, page: idx, rects: (byPage[idx] ?? []).map { AnnotationRect(x: $0.minX, y: $0.minY, w: $0.width, h: $0.height) },
                                colorHex: colorHex, text: clean)
            })
            controller.onAnnotated?()
            controller.clearSelection()
            applyAnnotations()
        }

        func selectionMenuItems() -> [NSMenuItem] {
            var items: [NSMenuItem] = []
            let hl = NSMenuItem(title: "高亮", action: nil, keyEquivalent: "")
            hl.image = NSImage(systemSymbolName: "highlighter", accessibilityDescription: nil)
            let sub = NSMenu()
            for (name, c) in zip(["黄色", "绿色", "蓝色", "粉色", "紫色"], HighlightColor.all) {
                let it = ClosureMenuItem(title: name) { [weak self] in self?.controller.apply(.highlight(c.hex)) }
                it.image = Self.swatch(c.hex)
                sub.addItem(it)
            }
            hl.submenu = sub
            items.append(hl)
            items.append(ClosureMenuItem(title: "下划线", symbol: "underline") { [weak self] in self?.controller.apply(.underline("#E5609B")) })
            items.append(.separator())
            items.append(ClosureMenuItem(title: "翻译", symbol: "character.bubble") { [weak self] in self?.controller.apply(.translate) })
            items.append(ClosureMenuItem(title: "解释", symbol: "lightbulb") { [weak self] in self?.controller.apply(.explain) })
            items.append(ClosureMenuItem(title: "问 Codex…", symbol: "bubble.left.and.text.bubble.right") { [weak self] in self?.controller.apply(.ask) })
            items.append(ClosureMenuItem(title: "加入笔记", symbol: "note.text.badge.plus") { [weak self] in self?.controller.apply(.note) })
            return items
        }

        func annotationMenu(_ id: String) -> NSMenu {
            let menu = NSMenu()
            guard let item = store.items.first(where: { $0.id == id }) else { return menu }
            menu.addItem(ClosureMenuItem(title: item.note.isEmpty ? "添加批注…" : "编辑批注…", symbol: "square.and.pencil") { [weak self] in self?.editNote(id) })
            let colors = NSMenuItem(title: "颜色", action: nil, keyEquivalent: "")
            let sub = NSMenu()
            for (name, c) in zip(["黄色", "绿色", "蓝色", "粉色", "紫色"], HighlightColor.all) {
                let it = ClosureMenuItem(title: name) { [weak self] in
                    guard let self, var a = self.store.items.first(where: { $0.id == id }) else { return }
                    a.colorHex = c.hex
                    self.store.update(a)
                    self.applyAnnotations()
                }
                it.image = Self.swatch(c.hex)
                sub.addItem(it)
            }
            colors.submenu = sub
            menu.addItem(colors)
            menu.addItem(ClosureMenuItem(title: "复制文字", symbol: "doc.on.doc") { copyToPasteboard(item.text) })
            menu.addItem(ClosureMenuItem(title: "翻译这段", symbol: "character.bubble") { [weak self] in self?.controller.onAction?(.translate, item.text, item.page) })
            menu.addItem(ClosureMenuItem(title: "问 Codex…", symbol: "bubble.left.and.text.bubble.right") { [weak self] in self?.controller.onAction?(.ask, item.text, item.page) })
            menu.addItem(.separator())
            menu.addItem(ClosureMenuItem(title: "删除标注", symbol: "trash") { [weak self] in
                self?.store.remove(id)
                self?.applyAnnotations()
            })
            return menu
        }

        func editNote(_ id: String) {
            guard let item = store.items.first(where: { $0.id == id }), let v = view else { return }
            // 在标注旁边弹出小窗编辑（以前是模态对话框）
            var rect = NSRect(x: v.bounds.midX, y: v.bounds.midY, width: 1, height: 1)
            if let anns = rendered[id], let first = anns.first, let page = first.page {
                rect = anns.filter { $0.page === page }.map { v.convert($0.bounds, from: page) }.reduce(v.convert(first.bounds, from: page)) { $0.union($1) }
            }
            NotePopover.show(initial: item.note, context: item.text, relativeTo: rect, of: v) { [weak self] note in
                guard let self, var a = self.store.items.first(where: { $0.id == id }) else { return }
                a.note = note
                self.store.update(a)
                self.applyAnnotations()
            }
        }

        static func swatch(_ hex: String) -> NSImage {
            let img = NSImage(size: NSSize(width: 12, height: 12))
            img.lockFocus()
            NSColor(hex: hex).setFill()
            NSBezierPath(ovalIn: NSRect(x: 1, y: 1, width: 10, height: 10)).fill()
            img.unlockFocus()
            return img
        }
    }
}

/// 就地弹出的批注编辑小窗（代替以前的模态对话框）。点保存或在窗外点击都会保存，Esc 放弃修改
@MainActor
enum NotePopover {
    private static var current: NSPopover?

    static func show(initial: String, context: String, relativeTo rect: NSRect, of view: NSView, onSave: @escaping (String) -> Void) {
        current?.close()
        let pop = NSPopover()
        pop.behavior = .transient
        pop.animates = true
        let state = NoteEditorState(text: initial)
        var finished = false
        let finish: (Bool) -> Void = { save in
            guard !finished else { return }
            finished = true
            if save, state.text != initial { onSave(state.text) }
            pop.close()
            // 断开 popover → 视图 → state → delegate → popover 的引用环
            DispatchQueue.main.async {
                state.onFinish = nil
                state.retainedDelegate = nil
                if current === pop { current = nil }
            }
        }
        state.onFinish = finish
        let host = NSHostingController(rootView: NoteEditorView(state: state, context: context))
        host.sizingOptions = [.preferredContentSize]
        pop.contentViewController = host
        let delegate = PopoverCloseHandler { finish(true) }
        state.retainedDelegate = delegate
        pop.delegate = delegate
        pop.show(relativeTo: rect, of: view, preferredEdge: .maxY)
        current = pop
    }
}

@Observable
@MainActor
final class NoteEditorState {
    var text: String
    @ObservationIgnored var onFinish: ((Bool) -> Void)?
    @ObservationIgnored var retainedDelegate: AnyObject?
    init(text: String) { self.text = text }
}

struct NoteEditorView: View {
    @Bindable var state: NoteEditorState
    let context: String
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(context.prefix(160) + (context.count > 160 ? "…" : ""))
                .font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(3)
            TextEditor(text: $state.text)
                .font(.system(size: 13))
                .focused($focused)
                .frame(height: 96)
                .scrollContentBackground(.hidden)
                .padding(4)
                .background(.background, in: RoundedRectangle(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(.separator))
            HStack {
                Text("⌘↩ 保存 · Esc 取消").font(.system(size: 10.5)).foregroundStyle(.tertiary)
                Spacer()
                Button("取消") { state.onFinish?(false) }.keyboardShortcut(.cancelAction)
                Button("保存") { state.onFinish?(true) }.keyboardShortcut(.return, modifiers: .command).buttonStyle(.borderedProminent)
            }
            .controlSize(.small)
        }
        .padding(12)
        .frame(width: 320)
        .onAppear { focused = true }
    }
}

final class PopoverCloseHandler: NSObject, NSPopoverDelegate {
    let onClose: () -> Void
    init(onClose: @escaping () -> Void) { self.onClose = onClose }
    func popoverWillClose(_ notification: Notification) { onClose() }
}

/// 以闭包作为动作的菜单项
final class ClosureMenuItem: NSMenuItem {
    private let handler: () -> Void
    init(title: String, symbol: String? = nil, handler: @escaping () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(run), keyEquivalent: "")
        target = self
        if let symbol { image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) }
    }
    required init(coder: NSCoder) { fatalError() }
    @objc private func run() { handler() }
}

/// 把非 Sendable 的值（例如 PDFDocument）从后台任务交给主线程
struct UncheckedBox<T>: @unchecked Sendable {
    let value: T
    init(_ value: T) { self.value = value }
}
