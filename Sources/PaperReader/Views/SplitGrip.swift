import SwiftUI
import AppKit

/// 分栏拖动区域：系统分隔线只有 1pt 宽，且紧挨着 PDF / 列表的滚动条，鼠标很难“抓住”。
/// 这里在靠近分隔线的一侧放一条约 8pt 宽的透明区域：显示左右调整光标、悬停时高亮，
/// 拖动时直接调整所在 NSSplitView 的分隔线位置（保留系统的最小/最大宽度约束）。
final class SplitGripView: NSView {
    enum Side { case leading, trailing }

    var side: Side = .trailing
    var enabled = true { didSet { window?.invalidateCursorRects(for: self); needsDisplay = true } }

    private weak var splitView: NSSplitView?
    private var dividerIndex = -1
    private var hovering = false { didSet { if hovering != oldValue { needsDisplay = true } } }
    private var dragging = false { didSet { needsDisplay = true } }
    private var dragOffset: CGFloat = 0
    private var tracking: NSTrackingArea?

    static var debug = ProcessInfo.processInfo.environment["PR_DEBUG_GRIP"] != nil

    static func log(_ s: String) {
        let url = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("paperreader-debug.log")
        let line = s + "\n"
        if let h = try? FileHandle(forWritingTo: url) { h.seekToEndOfFile(); h.write(line.data(using: .utf8)!); try? h.close() }
        else { try? line.write(to: url, atomically: true, encoding: .utf8) }
    }

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        DispatchQueue.main.async { [weak self] in self?.locate() }
    }

    /// 找到包含自己的 NSSplitView，以及相邻分隔线的序号
    @discardableResult
    private func locate() -> Bool {
        if let sv = splitView, sv.window != nil, dividerIndex >= 0, dividerIndex < sv.arrangedSubviews.count - 1 { return true }
        splitView = nil
        dividerIndex = -1
        var v = superview
        while let s = v {
            if let sv = s as? NSSplitView, let i = sv.arrangedSubviews.firstIndex(where: { self.isDescendant(of: $0) }) {
                let d = side == .trailing ? i : i - 1
                if d >= 0 && d < sv.arrangedSubviews.count - 1 {
                    splitView = sv
                    dividerIndex = d
                    window?.invalidateCursorRects(for: self)
                    if Self.debug { Self.log("SplitGrip(\(side)) → \(type(of: sv)) divider \(d) of \(sv.arrangedSubviews.count) panes, vertical=\(sv.isVertical)") }
                    return true
                }
                // 这一层没有相邻分隔线（例如在最外侧），继续向上找
            }
            v = s.superview
        }
        if Self.debug { Self.log("SplitGrip(\(side)) → no split view found") }
        return false
    }

    private var active: Bool { enabled && splitView != nil }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard enabled else { return nil }
        if splitView == nil { locate() }
        return active ? super.hitTest(point) : nil
    }

    override func resetCursorRects() {
        if splitView == nil { locate() }
        if active { addCursorRect(bounds, cursor: .resizeLeftRight) }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let t = tracking { removeTrackingArea(t) }
        let t = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self, userInfo: nil)
        addTrackingArea(t)
        tracking = t
    }

    override func mouseEntered(with event: NSEvent) { if active { hovering = true } }
    override func mouseExited(with event: NSEvent) { hovering = false }

    override func mouseDown(with event: NSEvent) {
        guard active, let sv = splitView, dividerIndex < sv.arrangedSubviews.count - 1 else { return }
        let p = sv.convert(event.locationInWindow, from: nil)
        let pane = sv.arrangedSubviews[dividerIndex]
        dragOffset = pane.frame.maxX - p.x
        dragging = true
        NSCursor.resizeLeftRight.push()
    }

    override func mouseDragged(with event: NSEvent) {
        guard dragging, let sv = splitView, dividerIndex < sv.arrangedSubviews.count - 1 else { return }
        let p = sv.convert(event.locationInWindow, from: nil)
        sv.setPosition(p.x + dragOffset, ofDividerAt: dividerIndex)
    }

    override func mouseUp(with event: NSEvent) {
        if dragging { NSCursor.pop() }
        dragging = false
    }

    override func draw(_ dirtyRect: NSRect) {
        guard active, hovering || dragging else { return }
        let w: CGFloat = 2
        let x = side == .trailing ? bounds.maxX - w : bounds.minX
        NSColor.controlAccentColor.withAlphaComponent(dragging ? 0.75 : 0.45).setFill()
        NSBezierPath(rect: NSRect(x: x, y: bounds.minY, width: w, height: bounds.height)).fill()
    }
}

struct SplitGrip: NSViewRepresentable {
    var side: SplitGripView.Side
    var enabled: Bool = true

    func makeNSView(context: Context) -> SplitGripView {
        let v = SplitGripView()
        v.side = side
        v.enabled = enabled
        return v
    }

    func updateNSView(_ v: SplitGripView, context: Context) {
        v.side = side
        if v.enabled != enabled { v.enabled = enabled }
    }
}

extension View {
    /// 在视图靠近分隔线的一侧加宽拖动区域
    func splitGrip(_ side: SplitGripView.Side = .trailing, width: CGFloat = 8, enabled: Bool = true) -> some View {
        overlay(alignment: side == .trailing ? .trailing : .leading) {
            SplitGrip(side: side, enabled: enabled)
                .frame(width: width)
                .frame(maxHeight: .infinity)
        }
    }
}
