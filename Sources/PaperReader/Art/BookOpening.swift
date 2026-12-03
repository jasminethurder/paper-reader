import AppKit
import PaperCore
import SwiftUI

/// 从书架上取下来、正在翻开的一本书
struct BookOpening: Identifiable {
    let id = UUID()
    var paperId: String
    /// 封面在窗口里的位置
    var frame: CGRect
    var cover: CGImage
}

/// 需要时才去问某个视图在窗口里的位置（不用每次滚动都测量）
@MainActor
final class FrameProbe {
    fileprivate weak var view: NSView?
    var frame: CGRect? { view.flatMap { $0.window == nil ? nil : $0.convert($0.bounds, to: nil) } }
}

struct FrameReader: NSViewRepresentable {
    let probe: FrameProbe
    final class Clear: NSView { override func hitTest(_ point: NSPoint) -> NSView? { nil } }
    func makeNSView(context: Context) -> NSView { Clear() }
    func updateNSView(_ v: NSView, context: Context) { probe.view = v }
}

extension AppModel {
    /// 打开一篇论文。动效完整时，封面从原来的位置飞出来、翻开，露出正文
    func openBook(_ p: Paper, from frame: CGRect?) {
        guard Motion.isFull, opening == nil, let frame, frame.width > 24, hasOriginal(p.id) else { return activateTab(p.id) }
        let source = coverSource(p)
        let art = [600, 380, 240].lazy.compactMap { CoverStore.shared.cached(source, $0) }.first
        let r = ImageRenderer(content: CoverFace(paper: p, source: source, art: art, width: frame.width))
        // 封面要放大到整个阅读区，画得细一些
        r.scale = min(6, max(2, 1100 / frame.width))
        guard let img = r.cgImage else { return activateTab(p.id) }
        opening = BookOpening(paperId: p.id, frame: frame, cover: img)
    }

    /// 阅读区里已经是这篇论文，并且正文加载好了
    fileprivate func showsText(_ id: String) -> Bool {
        guard selection == [id] else { return true }
        let s = readerSession(for: id)
        return !s.mode.isPDF || [s.originalCtl, s.translatedCtl].contains { $0.view?.document != nil && !$0.isLoading }
    }
}

struct BookOpeningView: NSViewRepresentable {
    @Environment(AppModel.self) private var model
    let opening: BookOpening

    func makeNSView(context: Context) -> BookOpeningCanvas {
        let v = BookOpeningCanvas()
        let model = self.model, o = opening
        v.start = { v in
            // 纸铺满阅读区之后再换成正文，这样看不到界面切换
            v.play(o, covered: { model.activateTab(o.paperId) }, ready: { model.showsText(o.paperId) },
                   done: { if model.opening?.id == o.id { model.opening = nil } })
        }
        return v
    }

    func updateNSView(_ v: BookOpeningCanvas, context: Context) {}
}

/// 全部交给 Core Animation 播放：这时主线程正忙着加载 PDF，画面也不会卡
final class BookOpeningCanvas: NSView {
    var start: ((BookOpeningCanvas) -> Void)?

    /// 各段时间（秒）：封面飞出并翻开、纸铺满、纸淡出
    static let flight = 0.46, reveal = 0.34

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer = CALayer()
        layer?.isGeometryFlipped = true
        layer?.masksToBounds = true
    }

    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// SwiftUI 放进窗口、给出大小的先后不一定，也不一定会触发 layout：几处都试一下，等位置定下来再开始
    private func begin() {
        guard start != nil else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, self.window != nil, self.bounds.width > 10, let s = self.start else { return }
            self.start = nil
            s(self)
        }
    }

    override func layout() { super.layout(); begin() }
    override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); begin() }
    override func setFrameSize(_ size: NSSize) { super.setFrameSize(size); begin() }

    func play(_ o: BookOpening, covered: @escaping () -> Void, ready: @escaping () -> Bool, done: @escaping () -> Void) {
        guard let root = layer else { return done() }
        let from = convert(o.frame, from: nil), to = bounds
        var lens = CATransform3DIdentity
        lens.m34 = -1 / max(1400, bounds.width * 1.6)
        root.sublayerTransform = lens

        let page = CALayer(), cover = CALayer(), shade = CAGradientLayer()
        let dark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        page.backgroundColor = dark ? inkColor(0x232120) : inkColor(0xFDFAF3)
        page.frame = to
        page.shadowColor = .black
        page.shadowOpacity = 0.35
        page.shadowRadius = 22
        page.shadowOffset = CGSize(width: 0, height: 10)
        // 靠书脊的一侧略暗
        shade.frame = CGRect(x: 0, y: 0, width: to.width, height: to.height)
        shade.startPoint = CGPoint(x: 0, y: 0.5)
        shade.endPoint = CGPoint(x: 0.14, y: 0.5)
        shade.colors = [inkColor(0, 0.22), inkColor(0, 0)]
        page.addSublayer(shade)
        cover.contents = o.cover
        cover.contentsGravity = .resize
        cover.anchorPoint = CGPoint(x: 0, y: 0.5)
        cover.bounds = CGRect(origin: .zero, size: to.size)
        cover.position = CGPoint(x: to.minX, y: to.midY)
        cover.isDoubleSided = false
        // 翻开后停在背面，看不见
        cover.transform = CATransform3DMakeRotation(-.pi * 0.62, 0, 1, 0)
        root.addSublayer(page)
        root.addSublayer(cover)

        let t0 = root.convertTime(CACurrentMediaTime(), from: nil), T = Self.flight
        let ease = CAMediaTimingFunction(controlPoints: 0.55, 0.02, 0.16, 1)
        func add(_ l: CALayer, _ key: String, _ values: [Any], times: [NSNumber], _ duration: Double, delay: Double = 0, _ fn: CAMediaTimingFunction) {
            let a = CAKeyframeAnimation(keyPath: key)
            a.values = values
            a.keyTimes = times
            a.duration = duration
            a.beginTime = t0 + delay
            a.fillMode = .both
            a.isRemovedOnCompletion = false
            a.timingFunctions = Array(repeating: fn, count: values.count - 1)
            a.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
            l.add(a, forKey: key)
        }
        let size0 = CGRect(origin: .zero, size: from.size), size1 = CGRect(origin: .zero, size: to.size)
        for (l, p0, p1) in [(page, CGPoint(x: from.midX, y: from.midY), CGPoint(x: to.midX, y: to.midY)),
                            (cover, CGPoint(x: from.minX, y: from.midY), CGPoint(x: to.minX, y: to.midY))] {
            add(l, "bounds", [NSValue(rect: size0), NSValue(rect: size1)], times: [0, 1], T, ease)
            add(l, "position", [NSValue(point: p0), NSValue(point: p1)], times: [0, 1], T, ease)
        }
        add(shade, "bounds", [NSValue(rect: size0), NSValue(rect: size1)], times: [0, 1], T, ease)
        add(shade, "position", [NSValue(point: CGPoint(x: from.width / 2, y: from.height / 2)), NSValue(point: CGPoint(x: to.width / 2, y: to.height / 2))], times: [0, 1], T, ease)
        // 先离开书架一点，再翻开
        add(cover, "transform.rotation.y", [0, -0.06, -Double.pi * 0.62], times: [0, 0.22, 1], T * 0.98, CAMediaTimingFunction(name: .easeInEaseOut))

        // 换界面、加载 PDF 时主线程会停一下。等正文真的换上来，纸才散去，不然书架会先透出来；最多等 1.2 秒
        func settle(_ left: Int) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) { MainActor.assumeIsolated { if ready() || left == 0 { leave() } else { settle(left - 1) } } }
        }
        func leave() {
            let a = CABasicAnimation(keyPath: "opacity")
            a.fromValue = 1
            a.duration = Self.reveal
            a.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            page.opacity = 0
            page.add(a, forKey: "opacity")
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.reveal) { MainActor.assumeIsolated(done) }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + T) { MainActor.assumeIsolated { covered(); settle(20) } }
    }
}
