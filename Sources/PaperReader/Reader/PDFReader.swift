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
    @ObservationIgnored var onAction: ((SelectionAction, String, Int) -> Void)?
    @ObservationIgnored var scrollPosition: PDFScrollPosition?
    @ObservationIgnored var lastReadingUse: TimeInterval = 0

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

    func zoomIn() { view?.zoomIn(nil); view?.autoScales = false }
    func zoomOut() { view?.zoomOut(nil); view?.autoScales = false }
    func fitWidth() { view?.autoScales = true }

    func apply(_ action: SelectionAction) {
        guard let v = view, let sel = v.currentSelection, let text = sel.string, !text.isEmpty else { return }
        let page = sel.pages.first.flatMap { v.document?.index(for: $0) } ?? pageIndex
        switch action {
        case .highlight(let hex): coordinator?.addAnnotation(kind: .highlight, colorHex: hex)
        case .underline(let hex): coordinator?.addAnnotation(kind: .underline, colorHex: hex)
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

    // MARK: 搜索

    func search(_ text: String) {
        searchText = text
        guard let v = view, let doc = v.document else { return }
        let q = text.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else {
            searchResults = []
            v.highlightedSelections = nil
            return
        }
        let results = doc.findString(q, withOptions: [.caseInsensitive, .diacriticInsensitive])
        for r in results { r.color = NSColor.systemYellow.withAlphaComponent(0.5) }
        searchResults = results
        searchIndex = 0
        v.highlightedSelections = results
        showSearchResult()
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

/// 自定义 PDFView：右键菜单、标注点击
final class ReaderPDFView: PDFView {
    weak var coordinator: PDFKitView.Coordinator?
    private var downPoint: NSPoint?
    private var handledClick = false

    override func layout() {
        super.layout()
        coordinator?.prepareViewport()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        coordinator?.prepareViewport()
    }

    override func mouseDown(with event: NSEvent) {
        downPoint = event.locationInWindow
        handledClick = false
        super.mouseDown(with: event)
        // PDFView 可能在 mouseDown 内部完成整个拖拽跟踪；若此时鼠标已松开，在这里处理单击
        if NSEvent.pressedMouseButtons & 1 == 0 { handleClick(event) }
    }

    override func mouseUp(with event: NSEvent) {
        super.mouseUp(with: event)
        handleClick(event)
    }

    /// 单击高亮：弹出颜色 / 批注 / 删除菜单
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
        if let ann = page.annotation(at: pp), let id = coord.annotationID(for: ann) {
            let menu = coord.annotationMenu(id)
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                menu.popUp(positioning: nil, at: pt, in: self)
            }
        }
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
        return base
    }
}

struct PDFKitView: NSViewRepresentable {
    let url: URL
    let reloadToken: String
    let controller: PDFController
    let store: AnnotationStore
    let annotationRevision: Int
    var initialPage: Int
    var dark: Bool
    var scrollPeer: PDFController?
    var supplementaryPDFs: [URL] = []

    func makeCoordinator() -> Coordinator { Coordinator(controller: controller, store: store) }

    func makeNSView(context: Context) -> ReaderPDFView {
        let v = ReaderPDFView()
        v.unregisterDraggedTypes()
        v.coordinator = context.coordinator
        v.autoScales = true
        v.displayMode = .singlePageContinuous
        v.displayDirection = .vertical
        v.displaysPageBreaks = true
        v.pageBreakMargins = NSEdgeInsets(top: 8, left: 8, bottom: 8, right: 8)
        v.backgroundColor = NSColor.underPageBackgroundColor
        v.interpolationQuality = .high
        context.coordinator.view = v
        controller.view = v
        controller.coordinator = context.coordinator
        context.coordinator.scrollPeer = scrollPeer
        context.coordinator.observe()
        context.coordinator.load(url: url, token: reloadToken, initialPage: initialPage, supplements: supplementaryPDFs)
        context.coordinator.setDark(dark)
        return v
    }

    func updateNSView(_ v: ReaderPDFView, context: Context) {
        let c = context.coordinator
        c.scrollPeer = scrollPeer
        if c.loadedToken != reloadToken {
            c.load(url: url, token: reloadToken, initialPage: initialPage, supplements: supplementaryPDFs)
        }
        if c.appliedRevision != annotationRevision { c.applyAnnotations() }
        c.setDark(dark)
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
        var loadedToken = ""
        var appliedRevision = -1
        private var rendered: [String: [PDFAnnotation]] = [:]
        private var lookup: [ObjectIdentifier: String] = [:]
        private var observers: [NSObjectProtocol] = []
        private var isDark = false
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

        func load(url: URL, token: String, initialPage: Int, supplements: [URL] = []) {
            loadedToken = token
            guard let v = view else { return }
            let position = controller.scrollPosition ?? PDFScrollPosition(page: initialPage, offset: 0)
            isLoading = true
            let doc = supplements.isEmpty ? PDFDocument(url: url) :
                (try? PaperPDF.document(at: url, appending: supplements)) ?? PDFDocument(url: url)
            v.document = doc
            rendered = [:]
            lookup = [:]
            let count = doc?.pageCount ?? 0
            controller.pageCount = count
            if count > 0 {
                let page = min(max(0, position.page), count - 1)
                pendingPosition = PDFScrollPosition(page: page, offset: page == position.page ? position.offset : 0)
                controller.pageIndex = page
            } else {
                pendingPosition = nil
            }
            applyAnnotations()
            isLoading = false
            prepareViewport()
        }

        func observe() {
            guard let v = view else { return }
            let nc = NotificationCenter.default
            observers.append(nc.addObserver(forName: .PDFViewSelectionChanged, object: v, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, let v = self.view else { return }
                    let s = v.currentSelection?.string ?? ""
                    if s != self.controller.selectedText { self.controller.selectedText = s }
                }
            })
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
                viewportObservers = [
                    nc.addObserver(forName: NSView.boundsDidChangeNotification, object: clip, queue: .main) { [weak self] _ in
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

        private func recordViewport() {
            guard !isLoading, !isApplyingScroll, pendingPosition == nil, controller.coordinator === self,
                  let clip = observedClip, let v = view else { return }
            updateReadingPosition(in: clip, view: v)
        }

        func synchronizeFromViewport() {
            guard !isLoading, !isApplyingScroll, pendingPosition == nil, controller.coordinator === self else { return }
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
            let target = position.mapped(from: sourceCount, to: controller.pageCount)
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
            isApplyingScroll = false
            return true
        }

        func setDark(_ dark: Bool) {
            guard dark != isDark, let v = view else { return }
            isDark = dark
            guard let dv = v.documentView else { return }
            dv.wantsLayer = true
            if dark {
                let invert = CIFilter(name: "CIColorInvert")!
                let hue = CIFilter(name: "CIHueAdjust")!
                hue.setValue(Float.pi, forKey: kCIInputAngleKey)
                dv.layer?.filters = [invert, hue]
            } else {
                dv.layer?.filters = nil
            }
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
            for idx in order {
                let rects = (byPage[idx] ?? []).map { AnnotationRect(x: $0.minX, y: $0.minY, w: $0.width, h: $0.height) }
                store.add(PaperAnnotation(kind: kind, page: idx, rects: rects, colorHex: colorHex, text: order.count == 1 ? clean : clean))
            }
            v.clearSelection()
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
            guard var item = store.items.first(where: { $0.id == id }) else { return }
            if let note = promptNote(item.note, context: item.text) {
                item.note = note
                store.update(item)
                applyAnnotations()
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

/// 弹出批注编辑框，返回 nil 表示取消
@MainActor
func promptNote(_ initial: String, context: String) -> String? {
    let alert = NSAlert()
    alert.messageText = "批注"
    alert.informativeText = String(context.prefix(200))
    let field = NSTextView(frame: NSRect(x: 0, y: 0, width: 320, height: 90))
    field.string = initial
    field.font = .systemFont(ofSize: 13)
    field.isRichText = false
    let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 320, height: 90))
    scroll.documentView = field
    scroll.hasVerticalScroller = true
    scroll.borderType = .bezelBorder
    alert.accessoryView = scroll
    alert.addButton(withTitle: "保存")
    alert.addButton(withTitle: "取消")
    alert.window.initialFirstResponder = field
    return alert.runModal() == .alertFirstButtonReturn ? field.string : nil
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
