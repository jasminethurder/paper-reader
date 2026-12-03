import AppKit
import SwiftUI

/// 案头的远山。图层由 Core Animation 合成，雾、水光、飞鸟、小舟都不占应用的 CPU；
/// 窗口看不见或切到别的应用时全部暂停
struct InkLandscapeView: NSViewRepresentable {
    var hour: InkHour
    var seed: UInt64 = 7
    /// 环境动画和视差
    var alive: Bool
    /// 第一次出现时播放“展卷”
    var opening = false

    func makeNSView(context: Context) -> InkCanvas { InkCanvas() }

    func updateNSView(_ v: InkCanvas, context: Context) { v.show(hour, seed: seed, alive: alive, opening: opening) }
}

final class InkCanvas: NSView {
    private struct Part { var layer: CALayer; var top, height, depth: CGFloat }

    private let stage = CALayer()
    private var parts: [Part] = []
    private var sun: CALayer?
    private var water: CALayer?
    private var movers: [CALayer] = []
    private var painting: InkPainting?
    private var wanted: (InkHour, UInt64)?
    private(set) var alive = false
    private var opening = false
    private var loading: Task<Void, Never>?

    private var pointer = CGPoint.zero
    private var drift = CGPoint.zero
    private var link: CADisplayLink?
    private var observers: [NSObjectProtocol] = []

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer = CALayer()
        layer?.masksToBounds = true
        layer?.isGeometryFlipped = true
        layer?.addSublayer(stage)
        stage.actions = Self.still
    }

    required init?(coder: NSCoder) { fatalError() }

    private static let still: [String: CAAction] = ["position": NSNull(), "bounds": NSNull(), "contents": NSNull(), "opacity": NSNull(), "sublayers": NSNull(), "transform": NSNull()]

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func show(_ hour: InkHour, seed: UInt64, alive: Bool, opening: Bool) {
        self.opening = opening
        if self.alive != alive {
            self.alive = alive
            animate()
        }
        guard wanted.map({ $0 != (hour, seed) }) ?? true else { return }
        wanted = (hour, seed)
        layer?.backgroundColor = inkColor(InkScene.of(hour).sky[1].1)
        if let p = InkPainting.cached(hour, seed: seed) { return present(p, fade: false) }
        loading?.cancel()
        loading = Task { [weak self] in
            guard let p = await InkPainting.paint(hour, seed: seed), let self, !Task.isCancelled, self.wanted.map({ $0 == (hour, seed) }) == true else { return }
            self.present(p, fade: true)
        }
    }

    /// 测试用：直接给一幅画好的
    func present(_ p: InkPainting, fade: Bool) {
        painting = p
        let scene = InkScene.of(p.hour)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        stage.sublayers?.forEach { $0.removeFromSuperlayer() }
        parts = []
        movers = []
        func add(_ img: CGImage, top: CGFloat, height: CGFloat, depth: CGFloat) {
            let l = CALayer()
            l.contents = img
            l.contentsGravity = .resize
            l.actions = Self.still
            stage.addSublayer(l)
            parts.append(Part(layer: l, top: top, height: height, depth: depth))
        }
        add(p.sky, top: 0, height: 1, depth: -1)
        if scene.night { addStars() }
        let s = CALayer()
        s.contents = p.sun
        s.actions = Self.still
        stage.addSublayer(s)
        sun = s
        for (i, r) in p.ridges.enumerated() {
            add(r.image, top: r.top, height: r.height, depth: r.depth)
            if i == 1, !scene.night { addBirds(scene) }
            if i < p.fogs.count { addFog(p.fogs[i], i) }
        }
        add(p.water, top: InkPainting.horizon, height: 1 - InkPainting.horizon, depth: 0.45)
        water = parts.last?.layer
        addGlints(scene)
        addBoat(scene)
        if let g = PaperGrain.tile {
            let l = CALayer()
            l.name = "grain"
            l.actions = Self.still
            l.backgroundColor = NSColor(patternImage: NSImage(cgImage: g, size: NSSize(width: 128, height: 128))).cgColor
            l.compositingFilter = "softLightBlendMode"
            l.opacity = scene.night ? 0.05 : 0.09
            stage.addSublayer(l)
            movers.append(l)
        }
        CATransaction.commit()
        place()
        if fade, Motion.level != .off {
            let a = CABasicAnimation(keyPath: "opacity")
            a.fromValue = 0
            a.duration = 0.7
            a.timingFunction = CAMediaTimingFunction(name: .easeOut)
            stage.add(a, forKey: "fade")
        }
        if opening, Motion.isFull { unroll() }
        animate()
    }

    // MARK: 摆放

    override func layout() {
        super.layout()
        place()
    }

    /// 改变大小时不一定会走 layout
    override func setFrameSize(_ size: NSSize) {
        super.setFrameSize(size)
        place()
    }

    private var unit: CGFloat { bounds.height }

    private func place() {
        guard let p = painting, bounds.height > 1 else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        stage.frame = bounds
        let h = bounds.height, w = fieldWidth, x0 = (bounds.width - w) / 2
        // 左右各多出一点，移动时不露边
        let bleed = w * 0.03
        for part in parts {
            part.layer.frame = CGRect(x: x0 - bleed + shift(part.depth).x, y: part.top * h + shift(part.depth).y, width: w + bleed * 2, height: part.height * h + (part.top + part.height > 0.99 ? 8 : 0))
        }
        let side = p.sunSide * h, c = sunCenter
        sun?.frame = CGRect(x: c.x - side / 2, y: c.y - side / 2, width: side, height: side)
        for m in movers { (m.value(forKey: "place") as? Placer)?.run(m, self) }
        stage.sublayers?.first { $0.name == "grain" }?.frame = bounds
        CATransaction.commit()
    }

    /// 画面按高度铺满；太宽太窄时才裁掉两边
    private var fieldWidth: CGFloat {
        let h = bounds.height
        return max(bounds.width, h * 1.42)
    }

    fileprivate var sunCenter: CGPoint {
        guard let p = painting else { return .zero }
        let w = fieldWidth, s = shift(-0.6)
        return CGPoint(x: (bounds.width - w) / 2 + p.sunCenter.x / InkPainting.aspect * w + s.x, y: p.sunCenter.y * bounds.height + s.y)
    }

    /// 视差：近处动得多，远处动得少，天空反向一点点
    private func shift(_ depth: CGFloat) -> CGPoint {
        CGPoint(x: -drift.x * (4 + depth * 13), y: depth < 0 ? -drift.y * 3 : 0)
    }

    // MARK: 会动的东西

    private final class Placer: NSObject {
        let f: (CALayer, InkCanvas) -> Void
        init(_ f: @escaping (CALayer, InkCanvas) -> Void) { self.f = f }
        func run(_ l: CALayer, _ v: InkCanvas) { f(l, v) }
    }

    private func mover(_ l: CALayer, _ f: @escaping (CALayer, InkCanvas) -> Void) {
        l.actions = Self.still
        l.setValue(Placer(f), forKey: "place")
        stage.addSublayer(l)
        movers.append(l)
    }

    private func addFog(_ f: InkPainting.Layer, _ i: Int) {
        let box = CALayer(), a = CALayer(), b = CALayer()
        for l in [a, b] {
            l.contents = f.image
            l.actions = Self.still
            box.addSublayer(l)
        }
        box.name = "fog\(i)"
        mover(box) { box, v in
            let h = v.bounds.height, w = v.fieldWidth * 1.06, x0 = (v.bounds.width - w) / 2
            box.frame = CGRect(x: x0, y: f.top * h, width: w * 2, height: f.height * h)
            a.frame = CGRect(x: 0, y: 0, width: w + 1, height: f.height * h)
            b.frame = CGRect(x: w, y: 0, width: w + 1, height: f.height * h)
        }
    }

    private func addStars() {
        var r = InkRandom(99)
        for _ in 0..<26 {
            let l = CALayer(), x = r.unit(), y = pow(r.unit(), 1.4) * 0.5, d = 1.6 + pow(r.unit(), 2) * 1.8
            l.backgroundColor = inkColor(0xFFF8E4)
            l.cornerRadius = d / 2
            l.opacity = 0.85
            l.name = "star"
            mover(l) { l, v in l.frame = CGRect(x: v.bounds.width * x, y: v.bounds.height * y, width: d, height: d) }
        }
        let m = CAGradientLayer()
        m.colors = [inkColor(0xFFF8E4, 0), inkColor(0xFFF8E4, 0.95)]
        m.startPoint = CGPoint(x: 0, y: 0.5)
        m.endPoint = CGPoint(x: 1, y: 0.5)
        m.name = "meteor"
        m.opacity = 0
        mover(m) { l, v in
            l.bounds = CGRect(x: 0, y: 0, width: v.bounds.height * 0.16, height: 1.4)
            l.position = CGPoint(x: v.bounds.width * 0.30, y: v.bounds.height * 0.12)
            l.setAffineTransform(CGAffineTransform(rotationAngle: 0.42))
        }
    }

    private static func wings(_ z: CGFloat, up: CGFloat) -> CGPath {
        let p = CGMutablePath()
        p.move(to: CGPoint(x: -z, y: -z * 0.42 * up))
        p.addQuadCurve(to: .zero, control: CGPoint(x: -z * 0.42, y: -z * 0.72 * up))
        p.addQuadCurve(to: CGPoint(x: z, y: -z * 0.42 * up), control: CGPoint(x: z * 0.42, y: -z * 0.74 * up))
        return p
    }

    private func addBirds(_ s: InkScene) {
        let flock = CALayer()
        flock.name = "flock"
        let spots: [(CGFloat, CGFloat, CGFloat)] = [(0, 0, 1), (0.042, -0.016, 0.8), (-0.038, -0.018, 0.72), (-0.074, -0.038, 0.6), (0.080, -0.042, 0.55)]
        for (i, s0) in spots.enumerated() {
            let b = CAShapeLayer()
            b.strokeColor = s.silhouette.fade(0.62)
            b.fillColor = nil
            b.lineCap = .round
            b.lineJoin = .round
            b.name = "bird\(i)"
            b.actions = Self.still
            flock.addSublayer(b)
            b.setValue(s0.2, forKey: "size")
        }
        mover(flock) { flock, v in
            let h = v.bounds.height
            flock.frame = CGRect(x: v.bounds.width * 0.52, y: h * 0.40, width: 1, height: 1)
            for (b, s0) in zip(flock.sublayers ?? [], spots) {
                let z = h * 0.0122 * s0.2
                b.position = CGPoint(x: s0.0 * h * 1.6, y: s0.1 * h)
                (b as? CAShapeLayer)?.path = Self.wings(z, up: 1)
                (b as? CAShapeLayer)?.lineWidth = h / 900 * 1.5 * (0.6 + s0.2 * 0.5)
            }
        }
    }

    private func addGlints(_ s: InkScene) {
        var r = InkRandom(41)
        for i in 0..<16 {
            let l = CALayer(), onPath = i < 10, t = pow(r.unit(), 1.2), dx = r.range(-1, 1), w = r.range(0.4, 1)
            l.backgroundColor = onPath ? inkColor(s.sun, s.night ? 0.75 : 0.55) : (s.night ? inkColor(0x9FB4DA, 0.35) : inkColor(0xFFFFFF, 0.65))
            l.name = "glint"
            l.opacity = 0.25
            mover(l) { l, v in
                let h = v.bounds.height, y = h * (InkPainting.horizon + 0.012 + 0.17 * t), len = h * (onPath ? 0.018 + 0.05 * t : 0.03 + 0.09 * t) * w
                let x = onPath ? v.sunCenter.x + dx * h * (0.012 + 0.035 * t) : v.bounds.width * (0.5 + dx * 0.48)
                l.frame = CGRect(x: x - len / 2, y: y, width: len, height: max(1, h / 900 * (0.9 + 1.2 * t)))
                l.cornerRadius = l.bounds.height / 2
            }
        }
    }

    private func addBoat(_ s: InkScene) {
        let boat = CALayer()
        boat.name = "boat"
        func shape(_ path: CGPath, fill: CGFloat = 0, stroke: CGFloat = 0, width: CGFloat = 1) -> CAShapeLayer {
            let l = CAShapeLayer()
            l.path = path
            l.fillColor = fill > 0 ? s.silhouette.fade(fill) : nil
            l.strokeColor = stroke > 0 ? s.silhouette.fade(stroke) : nil
            l.lineWidth = width
            l.lineCap = .round
            l.actions = Self.still
            return l
        }
        // 水里的影子单独一层，不跟着船摇
        let shade = CGMutablePath()
        for i in 0..<5 {
            shade.move(to: CGPoint(x: -40 + i * 7 + (i % 2) * 5, y: 8 + i * 5))
            shade.addLine(to: CGPoint(x: 42 - i * 9, y: 8 + i * 5))
        }
        let wake = shape(shade, stroke: 0.20, width: 2), hull = CALayer()
        wake.name = "wake"
        hull.name = "hull"
        let body = CGMutablePath()
        body.move(to: CGPoint(x: -50, y: -8))
        body.addCurve(to: CGPoint(x: 52, y: -11), control1: CGPoint(x: -26, y: 10), control2: CGPoint(x: 26, y: 10))
        body.addCurve(to: CGPoint(x: -50, y: -8), control1: CGPoint(x: 24, y: 1), control2: CGPoint(x: -24, y: 1))
        body.move(to: CGPoint(x: -20, y: 0))
        body.addCurve(to: CGPoint(x: 13, y: 0), control1: CGPoint(x: -17, y: -17), control2: CGPoint(x: 9, y: -17))
        body.closeSubpath()
        // 蓑笠翁
        body.move(to: CGPoint(x: 24, y: -2))
        body.addQuadCurve(to: CGPoint(x: 28, y: -18), control: CGPoint(x: 23, y: -12))
        body.addQuadCurve(to: CGPoint(x: 34, y: -3), control: CGPoint(x: 34, y: -12))
        body.closeSubpath()
        body.move(to: CGPoint(x: 21, y: -18))
        body.addLine(to: CGPoint(x: 28.5, y: -24))
        body.addLine(to: CGPoint(x: 36, y: -18))
        body.closeSubpath()
        let rod = CGMutablePath()
        rod.move(to: CGPoint(x: 29, y: -12))
        rod.addQuadCurve(to: CGPoint(x: 72, y: -30), control: CGPoint(x: 52, y: -25))
        let line = CGMutablePath()
        line.move(to: CGPoint(x: 72, y: -30))
        line.addLine(to: CGPoint(x: 73, y: 4))
        hull.actions = Self.still
        for l in [shape(body, fill: 0.92), shape(rod, stroke: 0.8, width: 1.1), shape(line, stroke: 0.8, width: 0.5)] { hull.addSublayer(l) }
        boat.addSublayer(wake)
        boat.addSublayer(hull)
        mover(boat) { boat, v in
            let h = v.bounds.height
            boat.bounds = .zero
            // 左边常有卡片，停在右下角的空处
            boat.position = CGPoint(x: v.bounds.width - max(h * 0.125, v.bounds.width * 0.115) - v.drift.x * 11, y: h * 0.905)
            boat.setAffineTransform(CGAffineTransform(scaleX: h / 900, y: h / 900))
        }
    }

    // MARK: 动画

    private func loop(_ key: String, _ values: [Any], _ duration: Double, times: [NSNumber]? = nil, fps: Float = 30, delay: Double = 0, smooth: Bool = true) -> CAKeyframeAnimation {
        let a = CAKeyframeAnimation(keyPath: key)
        a.values = values
        a.keyTimes = times
        a.duration = duration
        a.repeatCount = .infinity
        a.timeOffset = delay
        if smooth { a.timingFunctions = Array(repeating: CAMediaTimingFunction(name: .easeInEaseOut), count: values.count - 1) }
        a.preferredFrameRateRange = CAFrameRateRange(minimum: 12, maximum: fps, preferred: fps)
        a.isRemovedOnCompletion = false
        return a
    }

    private func animate() {
        guard painting != nil else { return }
        let on = alive && Motion.isFull
        func walk(_ l: CALayer, _ f: (CALayer) -> Void) {
            f(l)
            l.sublayers?.forEach { walk($0, f) }
        }
        for m in movers { walk(m) { l in l.removeAnimation(forKey: "live"); l.removeAnimation(forKey: "live2") } }
        guard on else {
            link?.invalidate()
            link = nil
            return
        }
        var r = InkRandom(5)
        for m in movers {
            switch m.name {
            case let n? where n.hasPrefix("fog"):
                let i = Int(n.dropFirst(3)) ?? 0
                let a = CABasicAnimation(keyPath: "position.x")
                let w = fieldWidth * 1.06
                a.byValue = i % 2 == 0 ? -w : -w
                a.duration = 210 - Double(i) * 34
                a.repeatCount = .infinity
                a.isRemovedOnCompletion = false
                a.preferredFrameRateRange = CAFrameRateRange(minimum: 10, maximum: 30, preferred: 24)
                m.add(a, forKey: "live")
                m.add(loop("opacity", [1, 0.72, 1], 17 + Double(i) * 5, fps: 15), forKey: "live2")
            case "star":
                let d = r.range(2.2, 6)
                m.add(loop("opacity", [0.9, r.range(0.1, 0.35), 0.9], d, fps: 20, delay: r.range(0, d)), forKey: "live")
            case "glint":
                let d = r.range(2.4, 5.5)
                let g = CAAnimationGroup()
                g.animations = [loop("opacity", [0.05, r.range(0.55, 0.95), 0.05], d, fps: 24), loop("transform.scale.x", [0.6, 1.15, 0.6], d, fps: 24)]
                g.duration = d
                g.repeatCount = .infinity
                g.timeOffset = r.range(0, d)
                g.isRemovedOnCompletion = false
                g.preferredFrameRateRange = CAFrameRateRange(minimum: 12, maximum: 30, preferred: 24)
                m.add(g, forKey: "live")
            case "meteor":
                // 二十多秒一颗，沿着自己的方向划过去
                let h = bounds.height, a = CGPoint(x: bounds.width * 0.30, y: h * 0.12), b = CGPoint(x: a.x + h * 0.42 * cos(0.42), y: a.y + h * 0.42 * sin(0.42))
                let g = CAAnimationGroup()
                g.animations = [loop("opacity", [0, 0, 1, 0, 0], 23, times: [0, 0.46, 0.475, 0.50, 1], fps: 60),
                                loop("position", [a, a, b, b].map { NSValue(point: $0) }, 23, times: [0, 0.46, 0.50, 1], fps: 60, smooth: false)]
                g.duration = 23
                g.repeatCount = .infinity
                g.isRemovedOnCompletion = false
                m.add(g, forKey: "live")
            case "flock":
                // 从左飞到右，飞出画面后隔一会儿再来
                let w = bounds.width, h = bounds.height
                let g = CAAnimationGroup()
                g.animations = [loop("transform.translation.x", [0, w * 0.62, w * 0.62, -w * 0.62, 0], 96, times: [0, 0.40, 0.55, 0.56, 1], fps: 30, smooth: false),
                                loop("transform.translation.y", [0, -h * 0.05, -h * 0.05, h * 0.03, 0], 96, times: [0, 0.40, 0.55, 0.56, 1], fps: 30)]
                g.duration = 96
                g.repeatCount = .infinity
                g.isRemovedOnCompletion = false
                m.add(g, forKey: "live")
                for b in m.sublayers ?? [] {
                    let z = h * 0.0122 * ((b.value(forKey: "size") as? CGFloat) ?? 1), d = r.range(2.6, 4.2)
                    // 扑几下，滑翔一阵
                    b.add(loop("path", [Self.wings(z, up: 1), Self.wings(z, up: -0.35), Self.wings(z, up: 1), Self.wings(z, up: -0.35), Self.wings(z, up: 0.8), Self.wings(z, up: 1)], d,
                               times: [0, 0.10, 0.20, 0.30, 0.42, 1], fps: 40, delay: r.range(0, d)), forKey: "live")
                }
            case "boat":
                m.sublayers?.first { $0.name == "hull" }?.add(loop("transform.rotation.z", [-0.018, 0.022, -0.018], 5.6, fps: 30), forKey: "live")
                m.sublayers?.first { $0.name == "hull" }?.add(loop("transform.translation.y", [0, 1.6, 0], 4.3, fps: 30), forKey: "live2")
                m.sublayers?.first { $0.name == "wake" }?.add(loop("opacity", [1, 0.55, 1], 4.3, fps: 20), forKey: "live")
            default: break
            }
        }
        pace()
    }

    /// 展卷：远山依次浮起，雾散开，太阳升起来
    private func unroll() {
        func play(_ l: CALayer, _ key: String, from: Any, _ duration: Double, delay: Double) {
            let a = CABasicAnimation(keyPath: key)
            a.fromValue = from
            a.duration = duration
            a.beginTime = l.convertTime(CACurrentMediaTime(), from: nil) + delay
            a.fillMode = .backwards
            a.timingFunction = CAMediaTimingFunction(controlPoints: 0.16, 0.84, 0.30, 1)
            l.add(a, forKey: "open-" + key)
        }
        let h = bounds.height
        for p in parts where p.depth >= 0 && p.layer !== water {
            play(p.layer, "transform.translation.y", from: h * (0.030 + 0.050 * p.depth), 1.5, delay: 0.10 + 0.13 * Double(p.depth) * 4)
            play(p.layer, "opacity", from: 0, 1.1, delay: 0.10 + 0.13 * Double(p.depth) * 4)
        }
        if let sun {
            play(sun, "transform.translation.y", from: h * 0.10, 2.2, delay: 0.15)
            play(sun, "opacity", from: 0, 1.4, delay: 0.15)
        }
        for m in movers {
            if m.name == "boat" {
                play(m, "transform.translation.x", from: -h * 0.10, 2.8, delay: 0.5)
                play(m, "opacity", from: 0, 1.0, delay: 0.5)
            } else if m.name == "flock" {
                play(m, "opacity", from: 0, 1.2, delay: 1.1)
            }
        }
    }

    // MARK: 视差与暂停

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }

    override func mouseMoved(with e: NSEvent) { aim(e) }
    override func mouseEntered(with e: NSEvent) { aim(e) }
    override func mouseExited(with e: NSEvent) { pointer = .zero; follow() }

    private func aim(_ e: NSEvent) {
        let p = convert(e.locationInWindow, from: nil)
        guard bounds.width > 1, bounds.height > 1 else { return }
        pointer = CGPoint(x: (p.x / bounds.width - 0.5) * 2, y: (p.y / bounds.height - 0.5) * 2)
        follow()
    }

    private func follow() {
        guard alive, Motion.isFull, link == nil, window != nil else { return }
        let l = displayLink(target: self, selector: #selector(step))
        l.add(to: .main, forMode: .common)
        link = l
    }

    /// 慢慢跟上鼠标，跟到了就停
    @objc private func step(_ l: CADisplayLink) {
        let dt = min(0.05, max(0.004, l.targetTimestamp - l.timestamp)), k = 1 - exp(-dt / 0.28)
        drift.x += (pointer.x - drift.x) * k
        drift.y += (pointer.y - drift.y) * k
        place()
        if abs(pointer.x - drift.x) < 0.002, abs(pointer.y - drift.y) < 0.002 {
            l.invalidate()
            link = nil
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        guard let w = window else {
            link?.invalidate()
            link = nil
            return
        }
        stage.contentsScale = w.backingScaleFactor
        let c = NotificationCenter.default
        for n in [NSWindow.didChangeOcclusionStateNotification, NSWindow.didMiniaturizeNotification, NSWindow.didDeminiaturizeNotification] {
            observers.append(c.addObserver(forName: n, object: w, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.pace() } })
        }
        for n in [NSApplication.didBecomeActiveNotification, NSApplication.didResignActiveNotification] {
            observers.append(c.addObserver(forName: n, object: nil, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.pace() } })
        }
        animate()
    }

    /// 看不见的时候停住，回来接着动
    private func pace() {
        let run = (window?.occlusionState.contains(.visible) ?? true) && Motion.isFront
        if run, stage.speed == 0 {
            let paused = stage.timeOffset
            stage.speed = 1
            stage.timeOffset = 0
            stage.beginTime = 0
            stage.beginTime = stage.convertTime(CACurrentMediaTime(), from: nil) - paused
        } else if !run, stage.speed != 0 {
            let now = stage.convertTime(CACurrentMediaTime(), from: nil)
            stage.speed = 0
            stage.timeOffset = now
        }
    }

    deinit { observers.forEach(NotificationCenter.default.removeObserver) }
}
