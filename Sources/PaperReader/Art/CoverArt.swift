import AppKit
import PaperCore

/// 书衣的一套配色，取自传统色
struct CoverPalette: Sendable {
    var name: String
    var paper: UInt32, ink: UInt32, a: UInt32, b: UInt32
    /// 点睛的一笔
    var hot: UInt32

    var isDark: Bool { Double((paper >> 16) & 255) * 0.3 + Double((paper >> 8) & 255) * 0.59 + Double(paper & 255) * 0.11 < 130 }

    static let all: [CoverPalette] = [
        .init(name: "月白", paper: 0xE3EAEA, ink: 0x2C4654, a: 0x7CA0AB, b: 0xC7B497, hot: 0xC0432F),
        .init(name: "米黄", paper: 0xF2E9D6, ink: 0x35342F, a: 0xB78A51, b: 0x87987A, hot: 0xBD3F2D),
        .init(name: "藕荷", paper: 0xEBDFE2, ink: 0x46374B, a: 0xA57C95, b: 0xD7A28C, hot: 0xB23648),
        .init(name: "石青", paper: 0x2B5784, ink: 0xEDF1EF, a: 0x8CB6D1, b: 0xE2C58A, hot: 0xEE7A55),
        .init(name: "石绿", paper: 0x35705F, ink: 0xEEF3E8, a: 0x93C2A6, b: 0xE6CE93, hot: 0xEE8A5C),
        .init(name: "黛蓝", paper: 0x26344A, ink: 0xEAE4D5, a: 0x7F95B8, b: 0xD9A85A, hot: 0xE26A4C),
        .init(name: "胭脂", paper: 0x87343F, ink: 0xF7EADF, a: 0xD58A7D, b: 0xE8CB92, hot: 0xF3D9A0),
        .init(name: "藤黄", paper: 0xE4B650, ink: 0x35291A, a: 0xB4632C, b: 0xF7E7B8, hot: 0xB5301F),
        .init(name: "竹青", paper: 0xC9D5C1, ink: 0x2B4637, a: 0x6B9075, b: 0xD8B87E, hot: 0xC24A30),
        .init(name: "玄墨", paper: 0x1F2023, ink: 0xE9E3D4, a: 0x8F8D86, b: 0xB99C6B, hot: 0xD2503B),
        .init(name: "霁蓝", paper: 0xBCD3DF, ink: 0x1F3D57, a: 0x5F8CAA, b: 0xF0DDB4, hot: 0xCB4A32),
        .init(name: "赭石", paper: 0xB9683F, ink: 0xFCF0DF, a: 0xE7B184, b: 0x5A2E20, hot: 0xFBE3B0),
    ]
}

/// 书衣的构图
enum CoverStyle: String, CaseIterable, Sendable {
    case contour, script, paths, aperture, stars, ridgelines, mountains, plum, lattice, waves

    /// 按领域选构图，同一领域也有几种，免得一架子书长得一样
    static func choices(_ category: String?) -> [CoverStyle] {
        let c = (category ?? "").lowercased()
        if c == "cs.ro" || c == "eess.sy" || c == "cs.sy" { return [.paths, .mountains, .waves, .contour, .plum, .ridgelines] }
        if c == "cs.cv" || c == "eess.iv" || c == "cs.gr" { return [.aperture, .lattice, .contour, .plum, .mountains] }
        if c == "cs.cl" || c == "cs.ir" { return [.script, .ridgelines, .stars, .plum] }
        if c == "cs.lg" || c == "stat.ml" || c == "cs.ne" { return [.contour, .ridgelines, .lattice, .paths] }
        if c == "cs.ai" || c == "cs.ma" || c == "cs.hc" { return [.stars, .plum, .script, .aperture, .mountains] }
        if c == "cs.sd" || c.hasPrefix("eess") { return [.ridgelines, .waves] }
        if c.hasPrefix("q-bio") { return [.plum, .contour] }
        if c.hasPrefix("math") || c.hasPrefix("physics") || c.hasPrefix("quant") || c.hasPrefix("astro") || c.hasPrefix("cond") { return [.mountains, .stars, .lattice, .waves] }
        return [.mountains, .plum, .waves, .stars, .lattice]
    }
}

/// 一篇论文的书衣：由编号决定，同一篇永远是同一张
struct CoverSpec: Hashable, Sendable {
    var style: CoverStyle
    var palette: Int
    var seed: UInt64

    /// variant：用户点“换一张”的次数
    init(_ p: Paper) { self.init(id: p.id, category: p.primaryCategory, variant: max(0, p.coverVariant ?? 0)) }

    init(id: String, category: String?, variant: Int = 0) {
        seed = InkRandom.seed(id) &+ UInt64(variant) &* 7_919
        var r = InkRandom(seed)
        let list = CoverStyle.choices(category)
        style = list[r.below(list.count)]
        palette = r.below(CoverPalette.all.count)
    }

    var colors: CoverPalette { CoverPalette.all[palette] }
}

enum CoverArt {
    /// 画一张。可以在后台线程调用
    static func image(_ s: CoverSpec, width: Int) -> CGImage? {
        let h = width * 4 / 3
        guard let c = CGContext.ink(width, h) else { return nil }
        draw(c, Double(width), Double(h), s)
        return c.makeImage()
    }

    static func draw(_ c: CGContext, _ W: Double, _ H: Double, _ spec: CoverSpec) {
        let p = spec.colors
        var r = InkRandom(spec.seed ^ 0x5EED)
        c.setFillColor(inkColor(p.paper))
        c.fill(CGRect(x: 0, y: 0, width: W, height: H))
        // 底色微微不匀，像染过的纸
        c.radial([(0, inkColor(0xFFFFFF, p.isDark ? 0.07 : 0.35)), (1, inkColor(0xFFFFFF, 0))], at: CGPoint(x: W * r.range(0.2, 0.8), y: H * r.range(0.55, 0.95)), W * 0.9)
        c.radial([(0, p.isDark ? inkColor(0, 0.18) : inkColor(p.a, 0.14)), (1, inkColor(p.a, 0))], at: CGPoint(x: W * r.range(0, 1), y: H * r.range(0, 0.35)), W * 0.95)
        c.saveGState()
        c.setLineCap(.round)
        c.setLineJoin(.round)
        let pen = Pen(c: c, W: W, H: H, p: p, seed: spec.seed)
        switch spec.style {
        case .contour: pen.contour(&r)
        case .script: pen.script(&r)
        case .paths: pen.paths(&r)
        case .aperture: pen.aperture(&r)
        case .stars: pen.stars(&r)
        case .ridgelines: pen.ridgelines(&r)
        case .mountains: pen.mountains(&r)
        case .plum: pen.plum(&r)
        case .lattice: pen.lattice(&r)
        case .waves: pen.waves(&r)
        }
        c.restoreGState()
        if let g = PaperGrain.tile {
            c.saveGState()
            c.setBlendMode(.softLight)
            c.setAlpha(0.13)
            c.draw(g, in: CGRect(x: 0, y: 0, width: 256, height: 256), byTiling: true)
            c.restoreGState()
        }
        // 书脊的压痕
        let spine = CGRect(x: 0, y: 0, width: W * 0.055, height: H)
        c.saveGState()
        c.clip(to: spine)
        c.linear([(0, inkColor(0, 0.16)), (0.35, inkColor(0, 0.03)), (0.6, inkColor(0xFFFFFF, 0.14)), (1, inkColor(0xFFFFFF, 0))], from: .zero, to: CGPoint(x: spine.maxX, y: 0))
        c.restoreGState()
    }

    /// 各种构图。坐标原点在左下角；下方四分之一左右会被题签盖住，画面重心放在上面
    private struct Pen {
        let c: CGContext
        let W: Double, H: Double
        let p: CoverPalette
        let seed: UInt64
        var ink: CGColor { inkColor(p.ink) }
        var a: CGColor { inkColor(p.a) }
        var b: CGColor { inkColor(p.b) }
        var hot: CGColor { inkColor(p.hot) }
        func pt(_ x: Double, _ y: Double) -> CGPoint { CGPoint(x: x * W, y: y * H) }

        /// 等高线，一条小路走到最低点（像一次梯度下降）
        func contour(_ r: inout InkRandom) {
            let fn = FieldNoise(seed &+ 2), gx = 110, gy = 146, f = r.range(1.5, 2.3), ox = r.range(0, 50), oy = r.range(0, 50)
            var v = [Float](repeating: 0, count: (gx + 1) * (gy + 1))
            for j in 0...gy { for i in 0...gx { v[j * (gx + 1) + i] = fn.fbm(Float(Double(i) / Double(gx) * f + ox), Float(Double(j) / Double(gy) * f * H / W + oy), 3) } }
            let lo = v.min() ?? 0, hi = v.max() ?? 1, levels = 15
            var mn = (gy / 2) * (gx + 1) + gx / 2
            for j in gy * 45 / 100...gy * 86 / 100 { for i in gx * 18 / 100...gx * 82 / 100 where v[j * (gx + 1) + i] < v[mn] { mn = j * (gx + 1) + i } }
            let corners = [(0.0, 0.0), (1.0, 0.0), (1.0, 1.0), (0.0, 1.0)]
            for k in 0..<levels {
                let t = Double(k) / Double(levels - 1), iso = lo + (hi - lo) * Float(0.04 + 0.92 * t)
                let path = CGMutablePath()
                for j in 0..<gy {
                    for i in 0..<gx {
                        let q = (v[j * (gx + 1) + i], v[j * (gx + 1) + i + 1], v[(j + 1) * (gx + 1) + i + 1], v[(j + 1) * (gx + 1) + i])
                        let side = (q.0 < iso, q.1 < iso, q.2 < iso, q.3 < iso)
                        if side.0 == side.1, side.1 == side.2, side.2 == side.3 { continue }
                        let vals = [q.0, q.1, q.2, q.3]
                        var hits: [CGPoint] = []
                        for e in 0..<4 {
                            let x = vals[e], y = vals[(e + 1) % 4]
                            guard (x < iso) != (y < iso) else { continue }
                            let s = Double((iso - x) / (y - x)), A = corners[e], B = corners[(e + 1) % 4]
                            hits.append(CGPoint(x: (Double(i) + A.0 + (B.0 - A.0) * s) / Double(gx) * W, y: (Double(j) + A.1 + (B.1 - A.1) * s) / Double(gy) * H))
                        }
                        if hits.count >= 2 { path.move(to: hits[0]); path.addLine(to: hits[1]) }
                        if hits.count == 4 { path.move(to: hits[2]); path.addLine(to: hits[3]) }
                    }
                }
                c.addPath(path)
                c.setStrokeColor(inkMix(a, ink, t).fade(0.5 + 0.35 * t))
                c.setLineWidth(W * (k % 5 == 0 ? 0.0046 : 0.0024))
                c.strokePath()
            }
            var x = Double(mn % (gx + 1)) / Double(gx), y = Double(mn / (gx + 1)) / Double(gy)
            let end = pt(x, y)
            var trail = [end]
            for _ in 0..<420 {
                let i = max(1, min(gx - 1, Int(x * Double(gx)))), j = max(1, min(gy - 1, Int(y * Double(gy))))
                let dx = Double(v[j * (gx + 1) + i + 1] - v[j * (gx + 1) + i - 1]), dy = Double(v[(j + 1) * (gx + 1) + i] - v[(j - 1) * (gx + 1) + i])
                let l = max(1e-6, (dx * dx + dy * dy).squareRoot())
                x += dx / l * 0.004 + 0.0006
                y += dy / l * 0.003
                if x < 0.05 || x > 0.95 || y < 0.05 || y > 0.95 { break }
                trail.append(pt(x, y))
            }
            c.setStrokeColor(hot)
            c.setLineWidth(W * 0.009)
            c.addLines(between: trail)
            c.strokePath()
            c.setFillColor(hot)
            c.dot(end, W * 0.026)
        }

        /// 看不懂的草书：一列列墨迹，粗细干湿不同
        func script(_ r: inout InkRandom) {
            let cols = 5, cw = W * 0.80 / Double(cols)
            for k in 0..<cols {
                var y = H * 0.93
                let cx = W * 0.90 - cw * (Double(k) + 0.5), stop = H * (k == cols - 1 ? r.range(0.45, 0.65) : r.range(0.05, 0.12))
                while y > stop {
                    let s = cw * r.range(0.50, 0.86), wet = r.range(0.45, 1), m = 2 + r.below(4)
                    var from = CGPoint(x: cx + s * r.range(-0.4, 0.1), y: y)
                    for q in 0..<m {
                        let to = CGPoint(x: cx + s * r.range(-0.48, 0.48), y: y - s * (Double(q + 1) / Double(m)) * r.range(0.6, 1.1))
                        stroke(from, to, bend: s * r.range(-0.5, 0.5), width: cw * r.range(0.035, 0.15), color: ink.fade(wet), &r)
                        from = q % 2 == 0 ? to : CGPoint(x: to.x + s * r.range(-0.3, 0.3), y: to.y + s * r.range(0, 0.25))
                    }
                    y -= s * r.range(1.05, 1.35)
                }
            }
        }

        /// 一笔：两头尖、中间粗
        func stroke(_ p0: CGPoint, _ p1: CGPoint, bend: Double, width: Double, color: CGColor, _ r: inout InkRandom) {
            let dx = p1.x - p0.x, dy = p1.y - p0.y, l = max(1, (dx * dx + dy * dy).squareRoot()), nx = -dy / l, ny = dx / l
            let m = CGPoint(x: (p0.x + p1.x) / 2 + nx * bend, y: (p0.y + p1.y) / 2 + ny * bend), steps = 26, press = r.range(0.2, 0.5)
            var left: [CGPoint] = [], right: [CGPoint] = []
            for i in 0...steps {
                let t = Double(i) / Double(steps), u = 1 - t
                let x = u * u * p0.x + 2 * u * t * m.x + t * t * p1.x, y = u * u * p0.y + 2 * u * t * m.y + t * t * p1.y
                let tx = 2 * u * (m.x - p0.x) + 2 * t * (p1.x - m.x), ty = 2 * u * (m.y - p0.y) + 2 * t * (p1.y - m.y), q = max(1e-6, (tx * tx + ty * ty).squareRoot())
                let w = width * (0.28 + 0.9 * pow(max(0, sin(.pi * pow(t, press + 0.35))), 0.8)) * r.range(0.92, 1.06)
                left.append(CGPoint(x: x - ty / q * w / 2, y: y + tx / q * w / 2))
                right.append(CGPoint(x: x + ty / q * w / 2, y: y - tx / q * w / 2))
            }
            c.setFillColor(color)
            c.addLines(between: left + right.reversed())
            c.closePath()
            c.fillPath()
        }

        /// 从一处到另一处的许多条轨迹，其中一条是选中的
        func paths(_ r: inout InkRandom) {
            let flip = r.unit() < 0.5, form = r.below(3), amp = r.range(0.75, 1.25), chosen = 8 + r.below(30)
            if flip {
                c.translateBy(x: W, y: 0)
                c.scaleBy(x: -1, y: 1)
            }
            let s = pt(r.range(0.12, 0.26), r.range(0.36, 0.48)), e = pt(r.range(0.70, 0.86), r.range(0.78, 0.90))
            for k in 0..<46 {
                let off = (Double(k) / 45 - 0.5) * 2, q = CGMutablePath()
                q.move(to: s)
                switch form {
                case 0:
                    q.addCurve(to: e, control1: CGPoint(x: s.x + W * (0.05 + 0.72 * max(0, off)), y: s.y + H * (0.06 + 0.50 * max(0, -off))),
                               control2: CGPoint(x: e.x - W * (0.05 + 0.74 * max(0, -off)), y: e.y - H * (0.04 + 0.50 * max(0, off))))
                case 1:
                    q.addCurve(to: e, control1: CGPoint(x: s.x + W * 0.34, y: s.y + H * off * 0.62 * amp), control2: CGPoint(x: e.x - W * 0.30, y: e.y - H * off * 0.50 * amp))
                default:
                    let m = CGPoint(x: W * 0.5 + W * off * 0.20, y: H * 0.60 - H * off * 0.26), k1 = CGPoint(x: s.x + W * 0.02, y: s.y + H * (0.22 - 0.22 * off))
                    q.addQuadCurve(to: m, control: k1)
                    q.addQuadCurve(to: e, control: CGPoint(x: m.x * 2 - k1.x, y: m.y * 2 - k1.y))
                }
                c.addPath(q)
                c.setStrokeColor(k == chosen ? hot : inkMix(a, ink, pow(abs(off), 0.7)).fade(0.62))
                c.setLineWidth(W * (k == chosen ? 0.0105 : 0.0030))
                c.strokePath()
            }
            c.setLineWidth(W * 0.009)
            c.setStrokeColor(hot)
            for (q, rad) in [(s, 0.022), (e, 0.036)] {
                c.setFillColor(inkColor(p.paper))
                c.dot(q, W * rad)
                c.ring(q, W * rad)
            }
            c.setFillColor(hot)
            c.dot(e, W * 0.013)
        }

        /// 光圈
        func aperture(_ r: inout InkRandom) {
            let ct = pt(r.range(0.36, 0.64), r.range(0.60, 0.68)), R = W * r.range(0.36, 0.42), blades = 7 + r.below(4), twist = r.range(0.5, 0.95), start = r.unit()
            for k in 0..<blades {
                let t0 = (Double(k) + start) / Double(blades) * 2 * .pi, t1 = t0 + 2 * .pi / Double(blades) * 1.9, inner = R * 0.30
                let q = CGMutablePath()
                q.addArc(center: ct, radius: R, startAngle: t0, endAngle: t1, clockwise: false)
                q.addQuadCurve(to: CGPoint(x: ct.x + cos(t0 + twist) * inner, y: ct.y + sin(t0 + twist) * inner), control: CGPoint(x: ct.x + cos(t1 - 0.2) * R * 0.55, y: ct.y + sin(t1 - 0.2) * R * 0.55))
                q.closeSubpath()
                c.addPath(q)
                c.setFillColor([ink, a, b][k % 3].fade(p.isDark ? 0.46 : 0.50))
                c.fillPath()
            }
            c.setLineWidth(W * 0.003)
            for k in 0..<3 {
                c.setStrokeColor(ink.fade(0.5 - 0.14 * Double(k)))
                c.ring(ct, R * (1.06 + 0.05 * Double(k)))
            }
            c.setFillColor(hot)
            c.dot(ct, R * 0.17)
        }

        /// 星宿图
        func stars(_ r: inout InkRandom) {
            for _ in 0..<150 {
                c.setFillColor(ink.fade(r.range(0.12, 0.5)))
                c.dot(pt(r.unit(), r.unit()), W * 0.0016 * r.range(0.6, 2.2))
            }
            let ct = pt(0.5, r.range(0.62, 0.68))
            c.setLineWidth(W * 0.0022)
            c.setStrokeColor(a.fade(0.42))
            for k in 1...4 {
                c.setLineDash(phase: 0, lengths: k % 2 == 0 ? [W * 0.008, W * 0.010] : [])
                c.ring(ct, W * 0.13 * Double(k) + W * 0.02)
            }
            c.setLineDash(phase: 0, lengths: [])
            c.setStrokeColor(a.fade(0.28))
            for k in 0..<4 {
                let t = Double(k) / 4 * 2 * .pi
                c.move(to: CGPoint(x: ct.x + cos(t) * W * 0.15, y: ct.y + sin(t) * W * 0.15))
                c.addLine(to: CGPoint(x: ct.x + cos(t) * W * 0.54, y: ct.y + sin(t) * W * 0.54))
                c.strokePath()
            }
            var all: [CGPoint] = []
            c.setStrokeColor(ink.fade(0.8))
            c.setLineWidth(W * 0.0042)
            for g in 0..<5 {
                let t0 = Double(g) / 5 * 2 * .pi + r.range(-0.2, 0.2), rad = W * r.range(0.14, 0.36)
                var q = CGPoint(x: ct.x + cos(t0) * rad, y: ct.y + sin(t0) * rad), dir = r.range(0, 6.28), line = [q]
                for _ in 0..<(2 + r.below(4)) {
                    dir += r.range(-1.1, 1.1)
                    let l = W * r.range(0.07, 0.15)
                    q = CGPoint(x: q.x + cos(dir) * l, y: q.y + sin(dir) * l)
                    line.append(q)
                }
                c.addLines(between: line)
                c.strokePath()
                all += line
            }
            let pick = r.below(all.count)
            for (i, q) in all.enumerated() {
                let z = W * (i == pick ? 0.028 : r.range(0.0105, 0.0180))
                c.setFillColor(inkColor(p.paper))
                c.dot(q, z * 1.5)
                c.setFillColor(i == pick ? hot : i % 4 == 0 ? b : ink)
                c.dot(q, z)
            }
        }

        /// 一叠波形，其中一条点亮
        func ridgelines(_ r: inout InkRandom) {
            let n = InkNoise(seed &+ 1), rows = 26, x0 = W * 0.11, x1 = W * 0.89, peak = r.range(0.35, 0.65), lit = 7 + r.below(12), m = 170
            c.beginTransparencyLayer(auxiliaryInfo: nil)
            for k in 0..<rows {
                let y0 = H * (0.88 - 0.56 * Double(k) / Double(rows - 1)), q = CGMutablePath()
                q.move(to: CGPoint(x: x0, y: y0))
                for i in 0...m {
                    let t = Double(i) / Double(m), env = exp(-pow((t - peak) / 0.17, 2)) + 0.06
                    q.addLine(to: CGPoint(x: x0 + (x1 - x0) * t, y: y0 + H * 0.125 * env * pow(n.fbm(t * 13 + Double(k) * 5.3, octaves: 4), 1.5) * 1.5))
                }
                guard let f = q.mutableCopy() else { continue }
                f.addLine(to: CGPoint(x: x1, y: y0 - H * 0.02))
                f.addLine(to: CGPoint(x: x0, y: y0 - H * 0.02))
                f.closeSubpath()
                // 前面的山挡住后面的线
                c.setBlendMode(.destinationOut)
                c.addPath(f)
                c.setFillColor(inkColor(0))
                c.fillPath()
                c.setBlendMode(.normal)
                c.addPath(q)
                c.setStrokeColor(k == lit ? hot : inkMix(ink, a, Double(k) / Double(rows) * 0.5))
                c.setLineWidth(W * (k == lit ? 0.0085 : 0.0045))
                c.strokePath()
            }
            c.endTransparencyLayer()
        }

        /// 远山红日
        func mountains(_ r: inout InkRandom) {
            let sun = pt(r.range(0.28, 0.75), r.range(0.66, 0.80)), R = W * r.range(0.085, 0.13)
            c.setFillColor(hot.fade(0.95))
            c.dot(sun, R)
            for k in 0..<5 {
                let t = Double(k) / 4, base = H * (0.46 - 0.095 * Double(k)), nn = InkNoise(seed &+ UInt64(k) &* 31 &+ 9), q = CGMutablePath()
                q.move(to: CGPoint(x: -5, y: -5))
                var top = 0.0
                for i in 0...260 {
                    let x = Double(i) / 260
                    let h = H * (0.17 - 0.015 * Double(k)) * pow(nn.fbm(x * 2.4 + 3, octaves: 5, gain: 0.44), 1.3) * 1.9 + H * 0.018 * nn.ridge(x * 9, octaves: 4)
                    top = max(top, base + h)
                    q.addLine(to: CGPoint(x: x * (W + 10) - 5, y: base + h))
                }
                q.addLine(to: CGPoint(x: W + 5, y: -5))
                q.closeSubpath()
                c.saveGState()
                c.beginTransparencyLayer(auxiliaryInfo: nil)
                c.addPath(q)
                c.clip()
                c.setFillColor(inkMix(a, ink, t))
                c.fill(CGRect(x: 0, y: 0, width: W, height: H))
                c.setBlendMode(.destinationIn)
                c.linear([(0, inkColor(0, t > 0.9 ? 0.9 : 0.02)), (1, inkColor(0, 0.86))], from: CGPoint(x: 0, y: base - H * 0.10), to: CGPoint(x: 0, y: top))
                c.endTransparencyLayer()
                c.restoreGState()
            }
            c.setStrokeColor(ink.fade(0.8))
            c.setLineWidth(W * 0.0042)
            for i in 0..<3 {
                let x = sun.x + W * (0.16 + 0.05 * Double(i)) * (sun.x > W / 2 ? -1 : 1), y = sun.y + H * (0.045 - 0.018 * Double(i)), z = W * 0.016
                c.move(to: CGPoint(x: x - z, y: y + z * 0.4))
                c.addQuadCurve(to: CGPoint(x: x, y: y), control: CGPoint(x: x - z * 0.4, y: y + z * 0.7))
                c.addQuadCurve(to: CGPoint(x: x + z, y: y + z * 0.4), control: CGPoint(x: x + z * 0.4, y: y + z * 0.7))
                c.strokePath()
            }
        }

        private struct Twig { var a, b: CGPoint; var w, o: Double }

        /// 一枝梅。先算出枝条，多试几枝，挑花开在画面里的那一枝
        func plum(_ r: inout InkRandom) {
            func grow(_ r: inout InkRandom) -> (twigs: [Twig], tips: [CGPoint]) {
                var twigs: [Twig] = [], tips: [CGPoint] = []
                func branch(_ from: CGPoint, _ angle: Double, _ len: Double, _ width: Double, _ depth: Int) {
                    var q = from, an = angle, w = width
                    for i in 0..<7 {
                        an += r.range(-0.24, 0.24)
                        let l = len / 7 * r.range(0.8, 1.2), to = CGPoint(x: q.x + cos(an) * l, y: q.y + sin(an) * l)
                        twigs.append(Twig(a: q, b: to, w: w, o: r.range(0.80, 0.98)))
                        q = to
                        w *= 0.91
                        // 快碰到边就往里弯
                        if q.x < W * 0.12 { an = an * 0.6 + 0.2 } else if q.x > W * 0.88 { an = an * 0.6 + 0.96 }
                        if q.y > H * 0.90 { an = cos(an) > 0 ? -0.35 : .pi + 0.35 }
                        if depth > 0, i > 0, r.unit() < 0.50 { branch(q, an + (i % 2 == 0 ? -1 : 1) * r.range(0.45, 0.95), len * r.range(0.38, 0.56), w * 0.56, depth - 1) }
                        if depth < 3, r.unit() < 0.36 { tips.append(q) }
                    }
                    tips.append(q)
                }
                let left = r.unit() < 0.5
                branch(CGPoint(x: left ? -W * 0.03 : W * 1.03, y: H * r.range(0.30, 0.46)), left ? r.range(0.40, 0.70) : .pi - r.range(0.40, 0.70), W, W * 0.036, 3)
                return (twigs, tips)
            }
            var best = grow(&r), score = -1.0
            for _ in 0..<14 {
                let t = grow(&r), inside = t.tips.filter { $0.x > W * 0.08 && $0.x < W * 0.92 && $0.y > H * 0.42 && $0.y < H * 0.95 }
                let xs = inside.map(\.x), spread = ((xs.max() ?? 0) - (xs.min() ?? 0)) / W, n = Double(max(1, t.tips.count))
                let s = min(1, Double(inside.count) / 26) * min(1, 52 / n) * spread * Double(inside.count) / n
                if s > score { score = s; best = t }
            }
            for t in best.twigs {
                c.setStrokeColor(ink.fade(t.o))
                c.setLineWidth(t.w)
                c.move(to: t.a)
                c.addLine(to: t.b)
                c.strokePath()
            }
            for (k, t) in best.tips.enumerated() {
                let R = W * r.range(0.016, 0.034), cc = CGPoint(x: t.x + r.range(-1, 1) * W * 0.012, y: t.y + r.range(-1, 1) * W * 0.012), rot = r.range(0, 6.28)
                // 三朵里有一朵是花苞
                if k % 3 == 2 {
                    c.setFillColor(hot.fade(0.95))
                    c.dot(cc, R * 0.5)
                    continue
                }
                c.setFillColor(hot.fade(0.74))
                for q in 0..<5 {
                    let th = rot + Double(q) / 5 * 2 * .pi
                    c.dot(CGPoint(x: cc.x + cos(th) * R * 0.78, y: cc.y + sin(th) * R * 0.78), R * 0.66)
                }
                c.setFillColor(b)
                c.dot(cc, R * 0.22)
            }
        }

        /// 窗棂：圆弧拼成的格子
        func lattice(_ r: inout InkRandom) {
            let n = InkNoise(seed &+ 1), m = 6, s = W * 0.80 / Double(m), ox = W * 0.10, oy = H * 0.5 - s * Double(m + 2) / 2 + H * 0.02
            for j in 0..<(m + 2) {
                for i in 0..<m {
                    let x = ox + Double(i) * s, y = oy + Double(j) * s, k = r.below(4), cell = CGRect(x: x, y: y, width: s, height: s)
                    if n.fbm(Double(i) * 0.5, Double(j) * 0.5, octaves: 2) > 0.56 {
                        c.setFillColor([a, b, ink][r.below(3)].fade(0.40))
                        c.fill(cell)
                    }
                    let corner = [CGPoint(x: x, y: y), CGPoint(x: x + s, y: y + s), CGPoint(x: x + s, y: y), CGPoint(x: x, y: y + s)][k]
                    c.saveGState()
                    c.clip(to: cell)
                    c.setStrokeColor(ink.fade(0.9))
                    c.setLineWidth(W * 0.0062)
                    c.ring(corner, s * 0.5)
                    c.ring(corner, s)
                    c.restoreGState()
                }
            }
            c.setFillColor(hot)
            c.dot(CGPoint(x: ox + (Double(r.below(m)) + 0.5) * s, y: oy + (Double(2 + r.below(m)) + 0.5) * s), s * 0.23)
            c.setStrokeColor(ink)
            c.setLineWidth(W * 0.009)
            c.stroke(CGRect(x: ox, y: oy, width: s * Double(m), height: s * Double(m + 2)))
        }

        /// 青海波上一轮日
        func waves(_ r: inout InkRandom) {
            let n = InkNoise(seed &+ 1), R = W * r.range(0.115, 0.150), sea = H * 0.64
            c.saveGState()
            c.clip(to: CGRect(x: 0, y: 0, width: W, height: sea))
            var y = sea, row = 0
            while y > -R {
                let t = 1 - max(0, y) / sea
                var x = row % 2 == 0 ? 0 : R
                while x < W + R * 2 {
                    let mood = n.fbm(x / W * 2.2 + 3, y / H * 3, octaves: 2)
                    for k in 0..<4 {
                        c.setFillColor(k % 2 == 0 ? inkMix(a, ink, min(1, 0.15 + 1.1 * t * mood)) : inkColor(p.paper))
                        c.dot(CGPoint(x: x, y: y - R), R * (1 - 0.24 * Double(k)))
                    }
                    x += R * 2
                }
                y -= R * 0.5
                row += 1
            }
            c.restoreGState()
            c.setFillColor(hot)
            c.dot(pt(r.range(0.3, 0.72), 0.80), W * 0.12)
        }
    }
}
