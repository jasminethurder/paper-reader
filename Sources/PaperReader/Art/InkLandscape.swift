import AppKit

/// 一天里的四个时辰，各有一幅远山
enum InkHour: String, CaseIterable, Codable, Identifiable, Sendable {
    case dawn, day, dusk, night
    var id: String { rawValue }
    var label: String {
        switch self {
        case .dawn: return "清晨"
        case .day: return "白天"
        case .dusk: return "黄昏"
        case .night: return "夜晚"
        }
    }
    var isDark: Bool { self == .night }

    static func at(_ date: Date = Date()) -> InkHour {
        switch Calendar.current.component(.hour, from: date) {
        case 5..<9: return .dawn
        case 9..<17: return .day
        case 17..<20: return .dusk
        default: return .night
        }
    }

    /// 题在画上的诗句
    var verse: (lines: [String], from: String) {
        switch self {
        case .dawn: return (["日出江花红胜火", "春来江水绿如蓝"], "白居易")
        case .day: return (["行到水穷处", "坐看云起时"], "王维")
        case .dusk: return (["落霞与孤鹜齐飞", "秋水共长天一色"], "王勃")
        case .night: return (["江天一色无纤尘", "皎皎空中孤月轮"], "张若虚")
        }
    }
}

/// 一个时辰的配色
struct InkScene: Sendable {
    /// 0 = 天顶，1 = 水天相接处
    var sky: [(Float, UInt32)]
    var far: UInt32, near: UInt32
    var sun: UInt32
    /// 日月的位置和半径。以画面高度为单位，y 从上往下
    var sunAt: (x: Float, y: Float), sunR: Float, halo: Float
    var mist: UInt32, water: UInt32
    var night = false

    static func of(_ h: InkHour) -> InkScene {
        switch h {
        case .dawn:
            return InkScene(sky: [(0, 0xDFE1E2), (0.45, 0xF1E5DA), (0.8, 0xFAD9C3), (1, 0xFBEBDD)], far: 0xD3C4C6, near: 0x3C4B57,
                            sun: 0xE2583A, sunAt: (0.665, 0.40), sunR: 0.047, halo: 0.5, mist: 0xFBF0E5, water: 0xD5D3D2)
        case .day:
            return InkScene(sky: [(0, 0xD3E2E1), (0.5, 0xE8EFEB), (1, 0xF8F6EE)], far: 0xC3D6D2, near: 0x1F4A4E,
                            sun: 0xFFFFFA, sunAt: (0.665, 0.375), sunR: 0.044, halo: 1.0, mist: 0xF8F7F1, water: 0xBFD3CF)
        case .dusk:
            return InkScene(sky: [(0, 0xA9AFCC), (0.4, 0xD6BFC8), (0.75, 0xF5BC93), (1, 0xFADFC0)], far: 0xC9A7AF, near: 0x33304C,
                            sun: 0xD33E25, sunAt: (0.655, 0.50), sunR: 0.056, halo: 0.6, mist: 0xFAE3CB, water: 0x9F93AE)
        case .night:
            return InkScene(sky: [(0, 0x070C18), (0.5, 0x121C33), (1, 0x34445F)], far: 0x44557A, near: 0x080D18,
                            sun: 0xF4EEDA, sunAt: (0.655, 0.385), sunR: 0.040, halo: 0.42, mist: 0x50628A, water: 0x0B1322, night: true)
        }
    }

    /// 剪影（小舟、飞鸟）用的墨色
    var silhouette: CGColor { inkMix(inkColor(near), inkColor(0x0B0E13), 0.55) }
}

/// 画好的一幅远山。分层保存，界面上做视差和雾气流动。位置都以画面高度为 1
struct InkPainting: @unchecked Sendable {
    struct Layer: @unchecked Sendable {
        var image: CGImage
        var top: CGFloat
        var height: CGFloat
        /// 0 = 最远，1 = 最近
        var depth: CGFloat
    }
    static let horizon: CGFloat = 0.80
    static let aspect: CGFloat = 1.6

    var hour: InkHour
    var sky: CGImage
    /// 日月和近处的光晕，正方形，边长 sunSide
    var sun: CGImage
    var sunCenter: CGPoint
    var sunSide: CGFloat
    var ridges: [Layer]
    /// 每层山前面的雾，左右可以无缝拼接
    var fogs: [Layer]
    var water: CGImage

    private static let cache: NSCache<NSString, Box> = {
        let c = NSCache<NSString, Box>()
        c.countLimit = 1
        return c
    }()
    private final class Box { let p: InkPainting; init(_ p: InkPainting) { self.p = p } }

    /// 画一幅大约要 0.2 秒，放在后台；最近一幅留着
    static func paint(_ hour: InkHour, seed: UInt64) async -> InkPainting? {
        let key = "\(hour.rawValue)/\(seed)" as NSString
        if let b = cache.object(forKey: key) { return b.p }
        let p = await Task.detached(priority: .userInitiated) { InkPainter(hour: hour, seed: seed, height: 1200).run() }.value
        if let p { cache.setObject(Box(p), forKey: key) }
        return p
    }

    static func cached(_ hour: InkHour, seed: UInt64) -> InkPainting? { cache.object(forKey: "\(hour.rawValue)/\(seed)" as NSString)?.p }
}

// MARK: - 作画

private typealias F3 = SIMD3<Float>
private func f3(_ h: UInt32) -> F3 { F3(Float((h >> 16) & 255), Float((h >> 8) & 255), Float(h & 255)) / 255 }
@inline(__always) private func mix(_ a: F3, _ b: F3, _ t: Float) -> F3 { a + (b - a) * t }
@inline(__always) private func ramp(_ a: Float, _ b: Float, _ x: Float) -> Float { let t = max(0, min(1, (x - a) / (b - a))); return t * t * (3 - 2 * t) }

/// 一块 RGBA 浮点画布（颜色未预乘）
private final class InkPlane: @unchecked Sendable {
    let w: Int, h: Int
    let px: UnsafeMutablePointer<SIMD4<Float>>

    init(_ w: Int, _ h: Int) {
        self.w = w
        self.h = h
        px = .allocate(capacity: w * h)
        px.initialize(repeating: .zero, count: w * h)
    }

    deinit { px.deallocate() }

    /// 每个像素算一次，按行并行。y 从上往下
    func fill(_ f: @Sendable (Int, Int) -> SIMD4<Float>) {
        DispatchQueue.concurrentPerform(iterations: h) { y in for x in 0..<w { px[y * w + x] = f(x, y) } }
    }

    /// grain：加一点颗粒，既是纸纹，也让渐变不出现色带
    func image(grain: Float = 0) -> CGImage? {
        var d = [UInt8](repeating: 0, count: w * h * 4)
        d.withUnsafeMutableBufferPointer { out in
            for i in 0..<(w * h) {
                let v = px[i], a = max(0, min(1, v.w))
                var z = UInt32(truncatingIfNeeded: i) &* 2_654_435_761
                z ^= z >> 15
                z = z &* 2_246_822_519
                z ^= z >> 13
                let g = Float(z & 1023) / 1023 - 0.5
                let alpha = UInt8(a * 255 + 0.5)
                for k in 0..<3 { out[i * 4 + k] = min(alpha, UInt8(max(0, min(255, (v[k] + g * grain) * a * 255 + 0.5 + g * 0.9)))) }
                out[i * 4 + 3] = alpha
            }
        }
        guard let p = CGDataProvider(data: Data(d) as CFData) else { return nil }
        return CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue), provider: p, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }
}

private struct InkPainter: Sendable {
    let hour: InkHour
    let seed: UInt64
    let height: Int
    var width: Int { Int(CGFloat(height) * InkPainting.aspect) }

    private struct Peak: Sendable { var c, h, l, r, p: Float }
    private struct Range: Sendable { var base, t, span, rough: Float; var peaks: [Peak] }

    /// 五层山。每层几组，主峰旁边带次峰；中间留白，让水天相接
    private func composition() -> [Range] {
        var r = InkRandom(seed)
        func rr(_ a: Double, _ b: Double) -> Float { Float(r.range(a, b)) }
        func group(_ c: Float, _ h: Float, _ w: Float, _ n: Int) -> [Peak] {
            var a = [Peak(c: c, h: h, l: w * rr(0.75, 1.1), r: w * rr(0.9, 1.35), p: rr(1.15, 1.5))]
            for i in 0..<n {
                let side: Float = i % 2 == 0 ? 1 : -1, k = Float(i / 2 + 1)
                a.append(Peak(c: c + side * w * (0.42 * k + rr(0, 0.25)), h: h * (0.80 - 0.17 * k + rr(-0.05, 0.08)), l: w * rr(0.45, 0.9), r: w * rr(0.5, 1.0), p: rr(1.1, 1.5)))
            }
            return a
        }
        return [
            Range(base: 0.735, t: 0.00, span: 0.26, rough: 0.16, peaks: group(0.30, 0.22, 0.30, 4) + group(1.02, 0.12, 0.34, 2) + group(1.52, 0.20, 0.30, 3)),
            Range(base: 0.755, t: 0.20, span: 0.30, rough: 0.20, peaks: group(0.17, 0.33, 0.22, 4) + group(0.62, 0.15, 0.22, 2) + group(1.44, 0.24, 0.24, 4)),
            Range(base: 0.775, t: 0.44, span: 0.27, rough: 0.22, peaks: group(0.44, 0.22, 0.20, 4) + group(1.62, 0.25, 0.22, 3) + group(1.10, 0.07, 0.25, 2)),
            Range(base: 0.790, t: 0.70, span: 0.21, rough: 0.22, peaks: group(0.02, 0.23, 0.22, 3) + group(0.30, 0.12, 0.16, 2) + group(1.34, 0.13, 0.20, 4)),
            Range(base: 0.803, t: 0.96, span: 0.15, rough: 0.20, peaks: group(1.60, 0.15, 0.17, 3) + group(0.06, 0.085, 0.20, 3)),
        ]
    }

    func run() -> InkPainting? {
        let s = InkScene.of(hour), H = Float(height), w = width, night = s.night
        let sun = f3(s.sun), mist = f3(s.mist), far = f3(s.far), near = f3(s.near), horizon = Float(InkPainting.horizon)
        let sc = SIMD2<Float>(Float(InkPainting.aspect) * s.sunAt.x, s.sunAt.y)
        let n = FieldNoise(seed &+ 3)

        // 天空（半分辨率，包含大范围的光晕和星星）
        let sw = w / 2, sh = height / 2, S = Float(sh)
        let sky = InkPlane(sw, sh), stops = s.sky.map { ($0.0, f3($0.1)) }
        sky.fill { x, y in
            let X = Float(x) / S, Y = Float(y) / S, t = min(1, Y / horizon)
            var i = 0
            while i < stops.count - 2 && t > stops[i + 1].0 { i += 1 }
            var c = mix(stops[i].1, stops[i + 1].1, ramp(0, 1, (t - stops[i].0) / (stops[i + 1].0 - stops[i].0)))
            c = mix(c, mist, max(0, n.fbm(X * 1.3 + 3, Y * 4.2, 5)) * (night ? 0.16 : 0.42) * ramp(0.02, 0.5, Y))
            let dx = X - sc.x, dy = Y - sc.y, d = (dx * dx + dy * dy).squareRoot()
            return SIMD4(mix(c, sun, min(1, exp(-d / 0.34) * 0.22 * s.halo)), 1)
        }
        if night {
            var r = InkRandom(seed &+ 8)
            for _ in 0..<240 {
                let x = r.below(sw - 1), y = Int(pow(r.unit(), 1.5) * Double(sh) * 0.6), k = Float(pow(r.unit(), 3.2)), i = y * sw + x, v = sky.px[i]
                sky.px[i] = SIMD4(mix(F3(v.x, v.y, v.z), f3(0xFBF3DD), 0.16 + 0.75 * k), 1)
            }
        }

        // 日月和近处的光晕
        let side: Float = 0.62, ds = Int(side * H * 0.75), D = Float(ds) / side
        let disc = InkPlane(ds, ds)
        disc.fill { x, y in
            let dx = (Float(x) + 0.5) / D - side / 2, dy = (Float(y) + 0.5) / D - side / 2, d = (dx * dx + dy * dy).squareRoot()
            let glow = min(1, exp(-d / 0.11) * 0.42 * s.halo) * ramp(side / 2, side / 2 * 0.55, d)
            let on = ramp(s.sunR + 0.0014, s.sunR - 0.0014, d)
            let face = mix(sun, mist, ramp(-0.2, 1.1, dy / s.sunR) * (night ? 0 : 0.34) + max(0, n.fbm(dx * 9 + 7, dy * 26, 3)) * (night ? 0.10 : 0.16))
            return SIMD4(mix(sun, face, on), glow + (1 - glow) * on * 0.97)
        }

        // 低分辨率合成图，只用来画水里的倒影
        let full = InkPlane(sw, sh)
        full.fill { x, y in sky.px[y * sw + x] }
        do {
            let cx = Int(sc.x * S), cy = Int(sc.y * S), q = Int(side * S / 2)
            for y in max(0, cy - q)..<min(sh, cy + q) {
                for x in max(0, cx - q)..<min(sw, cx + q) {
                    let u = min(ds - 1, (x - cx + q) * ds / (2 * q)), v = min(ds - 1, (y - cy + q) * ds / (2 * q)), p = disc.px[v * ds + u], b = full.px[y * sw + x]
                    full.px[y * sw + x] = SIMD4(mix(F3(b.x, b.y, b.z), F3(p.x, p.y, p.z), p.w), 1)
                }
            }
        }

        var ridges: [InkPainting.Layer] = [], fogs: [InkPainting.Layer] = []
        let comp = composition()
        for (k, L) in comp.enumerated() {
            let m = FieldNoise(seed &+ UInt64(k) &* 977 &+ 5), top = profile(L, m)
            // 平滑后的坡度决定笔触的走向
            let soft = (0..<w).map { i -> Float in
                let a = max(0, i - 19), b = min(w - 1, i + 19)
                return (top[b] - top[a]) / (Float(b - a) / H)
            }
            let t = L.t, base = L.base, span = L.span, sunX = sc.x
            let y0 = max(0, Int((base - (top.max() ?? 0) - 0.006) * H)), y1 = min(height, Int((horizon + 0.012) * H)), rows = y1 - y0
            guard rows > 0 else { continue }
            let color = mix(far, near, pow(t, 1.15)), ink = mix(color, night ? f3(0x03060C) : f3(0x10161C), 0.62)
            let plane = InkPlane(w, rows)
            plane.fill { xi, row in
                let x = Float(xi) / H, y = Float(row + y0) / H
                let d = y - (base - top[xi]) + m.at(x * 160, y * 160) * 0.0009 + m.at(x * 40, y * 40) * 0.0007, e: Float = 0.0009 + 0.0016 * (1 - t)
                if d < -e { return .zero }
                let slope = max(-1.5, min(1.5, soft[xi])), u = x + slope * d * 0.85 + m.at(x * 7, y * 5) * 0.010, deep = d / span
                // 大的明暗，加上顺着山势的细笔
                let fold = m.fbm(u * 7.5, d * 3.4 + 4, 3)
                let fine = max(0, m.at(u * 95, d * 9) * 0.6 + m.at(u * 210, d * 17 + 3) * 0.4)
                var dark = exp(-d / 0.010) * 0.30 + exp(-d / 0.055) * 0.34
                dark += max(0, fold) * 0.55 * exp(-d / (span * 0.5)) + fine * 0.62 * exp(-d / (span * 0.36)) * (0.35 + 0.65 * t)
                // 背光的一侧更暗
                dark *= 0.55 + 0.45 * ramp(-0.9, 0.9, sunX > x ? -slope : slope)
                var c = mix(color, ink, min(0.9, dark * (0.34 + 0.44 * t)))
                c = mix(c, mist, ramp(0.12, 1.0, deep + fold * 0.18) * 0.55)
                let a = 1 - ramp(0.46, 1.04, deep + m.fbm(x * 1.9 + 7, y * 9.5, 5) * 0.42)
                let veil = max(0, m.fbm(x * 1.1 + 20, y * 6.5, 4) - 0.10) * (night ? 0.5 : 0.8) * ramp(0.1, 0.6, deep)
                return SIMD4(mix(c, mist, min(0.8, veil)), ramp(-e, e, d) * a * (0.90 + 0.10 * t))
            }
            blend(plane, y0: y0, into: full, fog: k < 4 ? (m, base, (night ? 0.40 : 0.62) * (1 - 0.45 * t)) : nil, mist: mist)
            if let img = plane.image().flatMap({ k >= 2 ? trees($0, top: top, range: L, level: k, y0: y0, scene: s) : $0 }) {
                ridges.append(.init(image: img, top: CGFloat(y0) / CGFloat(height), height: CGFloat(rows) / CGFloat(height), depth: CGFloat(t)))
            }
            if k < 4, let f = fog(m, strength: (night ? 0.40 : 0.62) * (1 - 0.45 * t), mist: mist) {
                fogs.append(.init(image: f, top: CGFloat(base) - 0.012 - 0.10, height: 0.20, depth: CGFloat(t) + 0.1))
            }
        }

        // 水：天色加倒影，光从日月下面一路铺过来
        let water = f3(s.water), hz = Int(horizon * H), wr = height - hz, hazy = s.halo > 0.9
        let pool = InkPlane(w, wr)
        pool.fill { x, row in
            let X = Float(x) / H, d = Float(row) / H, q = d / (1 - horizon)
            let wob = n.at(X * 10 + 3, d * 120 / (0.35 + q)) * (0.0018 + 0.010 * q)
            let sy = min(Int(horizon * S) - 1, max(0, Int((horizon - d * (1.25 + 0.5 * q) - 0.006) * S + n.at(X * 5, d * 150 / (0.3 + q)) * S * 0.006 * q)))
            let sx = min(sw - 1, max(0, x / 2 + Int(wob * S))), v = full.px[sy * sw + sx]
            var c = mix(mist, water, ramp(0, 1, q * 0.95))
            c = mix(c, F3(v.x, v.y, v.z), (night ? 0.62 : 0.50) * (1 - q * 0.55) * ramp(0, 0.12, q))
            let glint = max(0, n.at(X * 7, d * 260 / (0.25 + q)) - 0.42) * ramp(0.02, 0.4, q)
            c = mix(c, night ? f3(0x9FB4DA) : F3(repeating: 1), glint * (night ? 0.22 : 0.55))
            let ripple = ramp(-0.15, 0.75, n.at(X * 9, d * 330 / (0.30 + q)) * 0.8 + n.at(X * 24, d * 500 / (0.30 + q)) * 0.3)
            let path = exp(-pow((X - sc.x) / (0.030 + 0.040 * q), 2)) * ripple * (1 - 0.55 * q)
            return SIMD4(mix(c, sun, min(0.7, path * (night ? 0.55 : 0.60) * (hazy ? 0.6 : 1))), 1)
        }
        guard let skyImage = sky.image(grain: night ? 0.008 : 0.013), let sunImage = disc.image(), let waterImage = pool.image(grain: 0.008), !ridges.isEmpty else { return nil }
        return InkPainting(hour: hour, sky: skyImage, sun: sunImage, sunCenter: CGPoint(x: CGFloat(sc.x), y: CGFloat(sc.y)), sunSide: CGFloat(side), ridges: ridges, fogs: fogs, water: waterImage)
    }

    /// 这一层山每一列的高度
    private func profile(_ L: Range, _ m: FieldNoise) -> [Float] {
        let H = Float(height), norm = log(Float(L.peaks.count)) / 46
        return (0..<width).map { xi in
            let x = Float(xi) / H
            var e: Float = 0, mx: Float = 0
            for p in L.peaks {
                let d = x - p.c, v = p.h * exp(-pow(abs(d) / (d < 0 ? p.l : p.r) * 1.5, p.p))
                e += exp(v * 46)
                mx = max(mx, v)
            }
            // 没有山的地方降到水面以下，近处不会连成一条平带
            let s = log(e) / 46 - norm - 0.034 * L.t * ramp(0.10, 0.0, mx)
            return s + L.rough * 0.16 * (m.ridged(x * 3.6 + 2, 6) - 0.45) * (0.25 + min(1, mx / 0.16)) + 0.010 * m.fbm(x * 2.1, 9, 2)
        }
    }

    private func blend(_ p: InkPlane, y0: Int, into full: InkPlane, fog: (FieldNoise, Float, Float)?, mist: F3) {
        let S = Float(full.h)
        DispatchQueue.concurrentPerform(iterations: full.h) { y in
            for x in 0..<full.w {
                let i = y * full.w + x, r = y * 2 - y0
                var v = full.px[i]
                if r >= 0, r < p.h, x * 2 < p.w {
                    let s = p.px[r * p.w + x * 2]
                    v = SIMD4(mix(F3(v.x, v.y, v.z), F3(s.x, s.y, s.z), s.w), 1)
                }
                if let (m, base, strength) = fog {
                    let X = Float(x) / S, Y = Float(y) / S, g = exp(-pow((Y - base + 0.012) / 0.040, 2))
                    if g > 0.01 { v = SIMD4(mix(F3(v.x, v.y, v.z), mist, max(0, min(1, g * (0.45 + 0.75 * m.fbm(X * 1.4 + 2, Y * 7 + 5, 5)) * strength))), 1) }
                }
                full.px[i] = v
            }
        }
    }

    /// 一条雾。横向周期是画面宽度，首尾相接
    private func fog(_ m: FieldNoise, strength: Float, mist: F3) -> CGImage? {
        let w = 640, h = 100, period = Float(InkPainting.aspect)
        let p = InkPlane(w, h)
        p.fill { xi, yi in
            let x = Float(xi) / Float(w) * period, y = Float(yi) / Float(h) * 0.20, t = Float(xi) / Float(w)
            func v(_ x: Float) -> Float { m.fbm(x * 1.4 + 2, y * 7 + 5, 5) }
            let f = v(x) * (1 - t) + v(x - period) * t
            return SIMD4(mist, max(0, min(1, exp(-pow((y - 0.10) / 0.040, 2)) * (0.45 + 0.75 * f) * strength)))
        }
        return p.image()
    }

    /// 山脊上的小树
    private func trees(_ img: CGImage, top: [Float], range L: Range, level: Int, y0: Int, scene s: InkScene) -> CGImage? {
        guard let c = CGContext.ink(img.width, img.height) else { return img }
        c.draw(img, in: CGRect(x: 0, y: 0, width: img.width, height: img.height))
        var r = InkRandom(seed &+ 77 &+ UInt64(level))
        let spots = InkNoise(seed &+ 12), W = Double(img.width), H = Double(height), q = H / 900
        let color = inkMix(inkMix(inkColor(s.far), inkColor(s.near), Double(L.t)), inkColor(s.night ? 0x05080F : 0x0D1318), 0.45)
        for _ in 0..<(level == 4 ? 900 : 620) {
            let x = r.unit() * (W - 1)
            if spots.fbm(x / W * 17 + Double(level) * 9, octaves: 3) < 0.53 { continue }
            let off = pow(r.unit(), 2.4) * 0.028, down = Double(L.base - top[Int(x)]) + off
            if down > Double(L.base) - 0.012 { continue }
            let y = Double(img.height) - (down * H - Double(y0)), z = q * r.range(0.9, 2.5) * (0.55 + 0.6 * Double(L.t))
            c.setFillColor(color.fade(r.range(0.25, 0.75) * (1 - off * 18)))
            c.fillEllipse(in: CGRect(x: x - z * 0.7, y: y - z * 0.5, width: z * 1.4, height: z * r.range(1.5, 3.0)))
        }
        return c.makeImage()
    }
}
