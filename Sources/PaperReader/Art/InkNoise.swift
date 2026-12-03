import AppKit

/// 可重复的随机数：同一个种子永远画出同一幅画
struct InkRandom: RandomNumberGenerator {
    private var s: UInt64
    init(_ seed: UInt64) { s = seed &+ 0x9E37_79B9_7F4A_7C15 }

    /// 由文字（论文编号）得到种子
    static func seed(_ text: String) -> UInt64 {
        var h: UInt64 = 0xCBF2_9CE4_8422_2325
        for b in text.utf8 { h = (h ^ UInt64(b)) &* 0x100_0000_01B3 }
        return h
    }

    mutating func next() -> UInt64 {
        s = s &+ 0x9E37_79B9_7F4A_7C15
        var z = s
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    mutating func unit() -> Double { Double(next() >> 11) / Double(1 << 53) }
    mutating func range(_ a: Double, _ b: Double) -> Double { a + (b - a) * unit() }
    mutating func below(_ n: Int) -> Int { Int(next() % UInt64(max(1, n))) }
}

/// 平滑噪声（逐点取值，画线条用）
struct InkNoise: Sendable {
    private let p: [Double]

    init(_ seed: UInt64) {
        var r = InkRandom(seed)
        p = (0..<512).map { _ in r.unit() }
    }

    private func at(_ i: Int) -> Double { p[((i % 512) + 512) % 512] }

    func value(_ x: Double) -> Double {
        let i = Int(floor(x)), f = x - floor(x), u = f * f * f * (f * (f * 6 - 15) + 10)
        return at(i) * (1 - u) + at(i + 1) * u
    }

    func value(_ x: Double, _ y: Double) -> Double {
        let j = Int(floor(y)), f = y - floor(y), u = f * f * (3 - 2 * f)
        func row(_ k: Int) -> Double {
            let i = Int(floor(x)), g = x - floor(x), v = g * g * (3 - 2 * g), o = k &* 57
            return at(i &+ o) * (1 - v) + at(i &+ 1 &+ o) * v
        }
        return row(j) * (1 - u) + row(j + 1) * u
    }

    func fbm(_ x: Double, octaves: Int = 5, gain: Double = 0.5) -> Double {
        var a = 1.0, f = 1.0, sum = 0.0, n = 0.0
        for k in 0..<octaves {
            sum += a * value(x * f + Double(k) * 17.3)
            n += a
            a *= gain
            f *= 2.03
        }
        return sum / n
    }

    func fbm(_ x: Double, _ y: Double, octaves: Int = 4) -> Double {
        var a = 1.0, f = 1.0, sum = 0.0, n = 0.0
        for k in 0..<octaves {
            sum += a * value(x * f + Double(k) * 13.7, y * f + Double(k) * 7.1)
            n += a
            a *= 0.5
            f *= 2.02
        }
        return sum / n
    }

    /// 山脊：尖峰朝上
    func ridge(_ x: Double, octaves: Int = 5) -> Double {
        var a = 1.0, f = 1.0, sum = 0.0, n = 0.0, w = 1.0
        for k in 0..<octaves {
            var v = 1 - abs(value(x * f + Double(k) * 31.7) * 2 - 1)
            v *= v * w
            w = min(1, max(0, v * 1.6))
            sum += a * v
            n += a
            a *= 0.48
            f *= 2.1
        }
        return sum / n
    }
}

/// 二维梯度噪声（逐像素画水墨用，速度优先）
final class FieldNoise: @unchecked Sendable {
    private let perm: UnsafeMutablePointer<Int32>
    private let gx: UnsafeMutablePointer<Float>, gy: UnsafeMutablePointer<Float>

    init(_ seed: UInt64) {
        var r = InkRandom(seed)
        var p = (0..<256).map { Int32($0) }
        p.shuffle(using: &r)
        perm = .allocate(capacity: 1024)
        for i in 0..<1024 { perm[i] = p[i & 255] }
        gx = .allocate(capacity: 256)
        gy = .allocate(capacity: 256)
        for i in 0..<256 {
            let a = Float(i) / 256 * 2 * .pi
            gx[i] = cos(a)
            gy[i] = sin(a)
        }
    }

    deinit {
        perm.deallocate()
        gx.deallocate()
        gy.deallocate()
    }

    /// 大约 -1…1
    @inline(__always) func at(_ x: Float, _ y: Float) -> Float {
        let fx = x.rounded(.down), fy = y.rounded(.down)
        let xi = Int(fx) & 255, yi = Int(fy) & 255, u = x - fx, v = y - fy
        let su = u * u * u * (u * (u * 6 - 15) + 10), sv = v * v * v * (v * (v * 6 - 15) + 10)
        let a = Int(perm[xi]) + yi, b = Int(perm[xi + 1]) + yi
        let h00 = Int(perm[a]), h01 = Int(perm[a + 1]), h10 = Int(perm[b]), h11 = Int(perm[b + 1])
        let n00 = gx[h00] * u + gy[h00] * v, n10 = gx[h10] * (u - 1) + gy[h10] * v
        let n01 = gx[h01] * u + gy[h01] * (v - 1), n11 = gx[h11] * (u - 1) + gy[h11] * (v - 1)
        let x0 = n00 + (n10 - n00) * su, x1 = n01 + (n11 - n01) * su
        return (x0 + (x1 - x0) * sv) * 1.5
    }

    @inline(__always) func fbm(_ x: Float, _ y: Float, _ octaves: Int) -> Float {
        var a: Float = 0.55, s: Float = 0, px = x, py = y
        for _ in 0..<octaves {
            s += a * at(px, py)
            a *= 0.5
            px = px * 2.03 + 11.7
            py = py * 2.03 + 5.3
        }
        return s
    }

    func ridged(_ x: Float, _ octaves: Int) -> Float {
        var a: Float = 0.55, s: Float = 0, px = x, w: Float = 1
        for k in 0..<octaves {
            var v = 1 - abs(at(px, Float(k) * 7.7 + 0.5))
            v = v * v * w
            w = min(1, v * 1.5)
            s += a * v
            a *= 0.5
            px = px * 2.07 + 3.1
        }
        return s
    }
}

// MARK: - 画图小工具

func inkColor(_ h: UInt32, _ a: Double = 1) -> CGColor {
    CGColor(srgbRed: Double((h >> 16) & 255) / 255, green: Double((h >> 8) & 255) / 255, blue: Double(h & 255) / 255, alpha: a)
}

func inkMix(_ a: CGColor, _ b: CGColor, _ t: Double) -> CGColor {
    guard let x = a.components, let y = b.components, x.count == 4, y.count == 4 else { return a }
    return CGColor(srgbRed: x[0] + (y[0] - x[0]) * t, green: x[1] + (y[1] - x[1]) * t, blue: x[2] + (y[2] - x[2]) * t, alpha: x[3] + (y[3] - x[3]) * t)
}

extension CGColor {
    func fade(_ a: Double) -> CGColor { copy(alpha: a) ?? self }
}

extension CGContext {
    static func ink(_ w: Int, _ h: Int) -> CGContext? {
        CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    }

    func linear(_ stops: [(Double, CGColor)], from a: CGPoint, to b: CGPoint) {
        guard let g = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: stops.map(\.1) as CFArray, locations: stops.map { CGFloat($0.0) }) else { return }
        drawLinearGradient(g, start: a, end: b, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    }

    func radial(_ stops: [(Double, CGColor)], at p: CGPoint, _ r: CGFloat) {
        guard let g = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: stops.map(\.1) as CFArray, locations: stops.map { CGFloat($0.0) }) else { return }
        drawRadialGradient(g, startCenter: p, startRadius: 0, endCenter: p, endRadius: r, options: [])
    }

    func dot(_ p: CGPoint, _ r: CGFloat) { fillEllipse(in: CGRect(x: p.x - r, y: p.y - r, width: r * 2, height: r * 2)) }
    func ring(_ p: CGPoint, _ r: CGFloat) { strokeEllipse(in: CGRect(x: p.x - r, y: p.y - r, width: r * 2, height: r * 2)) }
}

/// 一小块颗粒，平铺在画上当纸纹
enum PaperGrain {
    static let tile: CGImage? = {
        let n = 256
        var px = [UInt8](repeating: 0, count: n * n * 4)
        for i in 0..<(n * n) {
            var z = UInt32(truncatingIfNeeded: i) &* 2_654_435_761
            z ^= z >> 15
            z = z &* 2_246_822_519
            z ^= z >> 13
            let v = UInt8(z & 255)
            px[i * 4] = v
            px[i * 4 + 1] = v
            px[i * 4 + 2] = v
            px[i * 4 + 3] = 255
        }
        guard let p = CGDataProvider(data: Data(px) as CFData) else { return nil }
        return CGImage(width: n, height: n, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: n * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue), provider: p, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }()
}
