// 把窗口录像合成为 README 的动图和截图：
// - 剪辑：只保留需要的片段，等待的部分剪掉，剪辑处淡入淡出；
// - 镜头：按关键帧平滑推近、拉远；
// - 装裱：窗口放在宣纸底色上，四周一道细框，底下是淡墨远山；字幕是朱印加宋体，印章盖下来、字从左到右显出来；
// - 光标：照演示脚本写的 pointer.jsonl 逐帧画上（和界面里的悬停效果同步），点击有朱砂波纹；
// - 结尾淡回第一帧，循环播放没有跳变。
// 用法（在仓库根目录运行）：
//   compose frames <场景> <输出目录> <时刻…>       导出录像在这些时刻的画面（定坐标、对时间用）
//   compose sheet  <场景> <out.png> [间隔秒] [从] [到]   每隔几秒一格的总览图
//   compose render <scene.json> [--map captions.en.json] [--poster out.png]
//                                                  合成动图，写到标准输出：一行 JSON 头，之后每帧是 4 字节毫秒数 + RGB 数据
//   compose stills <stills.json> <输出目录>        合成静态图（PNG）
// 坐标一律用窗口的“点”，原点在左上角（录像是 2 倍像素）。时刻写秒数，或 events.jsonl 里的事件名加偏移，如 "click:add+0.5"。
import Accelerate
import AVFoundation
import CoreImage
import CoreImage.CIFilterBuiltins
import CoreText
import Foundation
import ImageIO
import UniformTypeIdentifiers

let gpu = CIContext(options: [.useSoftwareRenderer: false, .cacheIntermediates: false])
let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!
let root = "build/demo/scenes"
let windowRadius: CGFloat = 17          // 窗口圆角（点），比真实的略大一点，盖住录像里发黑的角

func say(_ s: String) { FileHandle.standardError.write(Data((s + "\n").utf8)) }
func fail(_ s: String) -> Never { say(s); exit(1) }
func json(_ path: String) -> [String: Any]? { FileManager.default.contents(atPath: path).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } }

// MARK: 录像

final class VideoSource {
    let reader: AVAssetReader, output: AVAssetReaderTrackOutput, duration: Double, pixelSize: CGSize
    private var pending: (Double, CVPixelBuffer)?, current: (Double, CVPixelBuffer)?, done = false

    init(_ url: URL) {
        let asset = AVURLAsset(url: url), sema = DispatchSemaphore(value: 0)
        var track: AVAssetTrack?, length = 0.0, size = CGSize.zero
        Task {
            track = try? await asset.loadTracks(withMediaType: .video).first
            length = (try? await asset.load(.duration).seconds) ?? 0
            size = (try? await track?.load(.naturalSize)) ?? .zero
            sema.signal()
        }
        sema.wait()
        guard let track else { fail("没有录像：\(url.path)") }
        (duration, pixelSize) = (length, size)
        reader = try! AVAssetReader(asset: asset)
        output = AVAssetReaderTrackOutput(track: track, outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
        output.alwaysCopiesSampleData = false
        reader.add(output)
        reader.startReading()
    }

    private func next() -> (Double, CVPixelBuffer)? {
        while let sb = output.copyNextSampleBuffer() {
            if let pb = CMSampleBufferGetImageBuffer(sb) { return (CMSampleBufferGetPresentationTimeStamp(sb).seconds, pb) }
        }
        done = true
        return nil
    }

    private lazy var first: Double = { if pending == nil, !done { pending = next() }; return pending?.0 ?? 0 }()

    /// 时刻 t（秒）显示的那一帧；t 必须单调不减
    func frame(at t: Double) -> (Double, CVPixelBuffer)? {
        let start = first
        while let p = pending, p.0 - start <= t + 1e-6 { current = p; pending = done ? nil : next() }
        return current ?? pending
    }
}

/// 一次录制：录像、操作日志、指针轨迹
final class Take {
    let src: VideoSource, scale: CGFloat, size: CGSize
    var firstWall = 0.0
    var events: [(t: Double, name: String)] = []
    var track: [(t: Double, p: CGPoint)] = []
    var presses: [(down: Double, up: Double)] = []
    var hides: [Double] = []
    private lazy var mask: CIImage = {
        let w = Int(src.pixelSize.width), h = Int(src.pixelSize.height)
        let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)!
        c.setFillColor(gray: 0, alpha: 1); c.fill(CGRect(x: 0, y: 0, width: w, height: h))
        c.setFillColor(gray: 1, alpha: 1)
        c.addPath(CGPath(roundedRect: CGRect(x: 0, y: 0, width: w, height: h), cornerWidth: windowRadius * scale, cornerHeight: windowRadius * scale, transform: nil)); c.fillPath()
        return CIImage(cgImage: c.makeImage()!)
    }()

    init(_ scene: String) {
        let dir = "\(root)/\(scene)"
        src = VideoSource(URL(fileURLWithPath: dir + "/rec.mp4"))
        let meta = json(dir + "/rec.mp4.json") ?? [:]
        firstWall = meta["firstFrameWallTime"] as? Double ?? 0
        scale = CGFloat(meta["scale"] as? Double ?? 2)
        size = CGSize(width: src.pixelSize.width / scale, height: src.pixelSize.height / scale)
        func lines(_ f: String) -> [[String: Any]] {
            ((try? String(contentsOfFile: dir + "/" + f, encoding: .utf8)) ?? "").split(separator: "\n").compactMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }
        }
        for o in lines("events.jsonl") { if let t = o["t"] as? Double, let e = o["e"] as? String { events.append((t - firstWall, e)) } }
        var down: Double?
        for o in lines("pointer.jsonl") {
            guard let t = (o["t"] as? Double).map({ $0 - firstWall }), let x = o["x"] as? Double, let y = o["y"] as? Double else { continue }
            switch o["k"] as? String {
            case "down": down = t
            case "up": if let d = down { presses.append((d, t)); down = nil }
            case "hide": hides.append(t)
            default: track.append((t, CGPoint(x: x, y: y)))
            }
        }
    }

    func time(_ v: Any?) -> Double {
        if let d = v as? Double { return d }
        guard let s = v as? String else { return 0 }
        if let d = Double(s) { return d }
        if let e = events.first(where: { $0.name == s }) { return e.t }
        var name = s, offset = 0.0
        if let r = s.range(of: #"[+-][0-9.]+$"#, options: .regularExpression), r.lowerBound > s.startIndex { name = String(s[..<r.lowerBound]); offset = Double(s[r]) ?? 0 }
        if name == "begin" { return offset }
        if name == "finish" { return src.duration + offset }
        guard let e = events.first(where: { $0.name == name }) else { fail("没有这个事件：\(name)") }
        return e.t + offset
    }

    /// 光标：位置、不透明度、是否按下、点击波纹进度
    func pointer(_ t: Double) -> (p: CGPoint, alpha: Double, pressed: Bool, ripple: Double?)? {
        guard let first = track.first, t > first.t - 0.3 else { return nil }
        // 二分找到 t 前后两个点，间隔很短时插值
        var lo = 0, hi = track.count - 1
        while lo < hi { let m = (lo + hi + 1) / 2; if track[m].t <= t { lo = m } else { hi = m - 1 } }
        var p = track[lo].p
        if lo + 1 < track.count, track[lo].t <= t {
            let a = track[lo], b = track[lo + 1]
            if b.t - a.t < 0.1 { let x = (t - a.t) / max(0.0001, b.t - a.t); p = CGPoint(x: a.p.x + (b.p.x - a.p.x) * x, y: a.p.y + (b.p.y - a.p.y) * x) }
        }
        var alpha = min(1, (t - first.t + 0.3) / 0.3)
        if let h = hides.last(where: { $0 <= t }) {
            // 藏起来之后，下一次移动时再出现
            let again = track.first { $0.t > h }?.t ?? .infinity
            alpha = t < again ? max(0, 1 - (t - h) / 0.25) : min(1, (t - again) / 0.2)
        }
        let press = presses.last { $0.down <= t }
        return alpha <= 0 ? nil : (p, alpha, press.map { t <= $0.up + 0.04 } ?? false, press.flatMap { t - $0.down < 0.6 ? (t - $0.down) / 0.6 : nil })
    }

    /// 镜头范围（窗口点）内的画面，缩放到 size 像素；窗口圆角外面换成底色
    func image(at t: Double, _ cam: CGRect, _ out: CGSize) -> (pts: Double, img: CGImage)? {
        guard let (pts, pb) = src.frame(at: t) else { return nil }
        let full = CIImage(cvPixelBuffer: pb), blend = CIFilter.blendWithMask()
        blend.inputImage = full
        blend.backgroundImage = CIImage(color: CIColor(red: 0.945, green: 0.918, blue: 0.863)).cropped(to: full.extent)
        blend.maskImage = mask
        let crop = CGRect(x: cam.minX * scale, y: full.extent.height - cam.maxY * scale, width: cam.width * scale, height: cam.height * scale)
        let f = CIFilter.lanczosScaleTransform()
        f.inputImage = (blend.outputImage ?? full).clampedToExtent().cropped(to: crop.insetBy(dx: -8, dy: -8)).transformed(by: CGAffineTransform(translationX: -crop.minX, y: -crop.minY))
        f.scale = Float(out.height / crop.height)
        f.aspectRatio = Float((out.width / crop.width) / (out.height / crop.height))
        guard let o = f.outputImage, let img = gpu.createCGImage(o, from: CGRect(origin: .zero, size: out), format: .RGBA8, colorSpace: sRGB) else { return nil }
        return (pts, img)
    }
}

// MARK: 画

func easeInOut(_ v: Double) -> Double { let x = min(1, max(0, v)); return x < 0.5 ? 4 * x * x * x : 1 - pow(-2 * x + 2, 3) / 2 }
func easeOut(_ v: Double) -> Double { let x = min(1, max(0, v)); return 1 - pow(1 - x, 3) }
func rgb(_ hex: String, _ a: CGFloat = 1) -> CGColor {
    let v = Int(hex.dropFirst(), radix: 16) ?? 0
    return CGColor(srgbRed: CGFloat(v >> 16 & 255) / 255, green: CGFloat(v >> 8 & 255) / 255, blue: CGFloat(v & 255) / 255, alpha: a)
}
let vermilion = "#B23A2C", ink = "#2B2A27"

func canvas(_ s: CGSize) -> CGContext {
    CGContext(data: nil, width: Int(s.width), height: Int(s.height), bitsPerComponent: 8, bytesPerRow: 0, space: sRGB, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
}

/// 一维噪声，画山脊线
func noise(_ x: Double, _ seed: Int) -> Double {
    func h(_ i: Int) -> Double { let v = sin(Double(i) * 127.1 + Double(seed) * 311.7) * 43758.5453; return v - floor(v) }
    let i = Int(floor(x)), f = x - floor(x), u = f * f * (3 - 2 * f)
    return h(i) * (1 - u) + h(i + 1) * u
}

/// 宣纸底：暖色渐变、底部几层淡墨远山、四周一道细框
func paper(_ size: CGSize, unit u: CGFloat, hills: CGFloat = 190) -> CGImage {
    let c = canvas(size)
    c.drawLinearGradient(CGGradient(colorsSpace: sRGB, colors: [rgb("#F7F2E7"), rgb("#EFE7D7")] as CFArray, locations: [0, 1])!, start: CGPoint(x: 0, y: size.height), end: .zero, options: [])
    for (k, l) in [(0.95, 0.07), (0.66, 0.085), (0.40, 0.10)].enumerated() {
        let base = hills * u * CGFloat(l.0), amp = hills * u * 0.42
        func y(_ x: CGFloat) -> CGFloat {
            let t = Double(x / u) / (250 - Double(k) * 45) + Double(k) * 7.3
            let n = noise(t, k) * 0.62 + noise(t * 2.3, k + 9) * 0.26 + noise(t * 5.1, k + 21) * 0.12
            return base + amp * CGFloat(n - 0.5) * 2
        }
        let p = CGMutablePath()
        p.move(to: CGPoint(x: 0, y: 0))
        for x in stride(from: CGFloat(0), through: size.width + 4, by: 4) { p.addLine(to: CGPoint(x: x, y: y(x))) }
        p.addLine(to: CGPoint(x: size.width, y: 0))
        c.saveGState(); c.addPath(p); c.clip()
        c.drawLinearGradient(CGGradient(colorsSpace: sRGB, colors: [rgb("#4C5A57", CGFloat(l.1) * 1.9), rgb("#4C5A57", 0)] as CFArray, locations: [0, 1])!,
                             start: CGPoint(x: 0, y: base + amp), end: CGPoint(x: 0, y: base - amp * 1.5), options: [])
        c.restoreGState()
    }
    c.setStrokeColor(rgb("#A98F63", 0.42)); c.setLineWidth(1.6 * u)
    c.stroke(CGRect(origin: .zero, size: size).insetBy(dx: 15 * u, dy: 15 * u))
    c.setStrokeColor(rgb("#A98F63", 0.22)); c.setLineWidth(1 * u)
    c.stroke(CGRect(origin: .zero, size: size).insetBy(dx: 20 * u, dy: 20 * u))
    return c.makeImage()!
}

/// 窗口：暖色阴影、圆角、一道发丝边
func window(_ c: CGContext, _ r: CGRect, radius: CGFloat, unit u: CGFloat, _ draw: () -> Void) {
    let path = CGPath(roundedRect: r, cornerWidth: radius, cornerHeight: radius, transform: nil)
    for (dy, blur, a) in [(18.0, 46.0, 0.22), (4.0, 12.0, 0.16)] {
        c.saveGState()
        c.setShadow(offset: CGSize(width: 0, height: -CGFloat(dy) * u), blur: CGFloat(blur) * u, color: rgb("#4A3620", CGFloat(a)))
        c.addPath(path); c.setFillColor(rgb("#F1EADC")); c.fillPath()
        c.restoreGState()
    }
    c.saveGState(); c.addPath(path); c.clip(); draw(); c.restoreGState()
    c.addPath(path); c.setStrokeColor(rgb("#3A2C1A", 0.16)); c.setLineWidth(1 * u); c.strokePath()
}

func arrow(_ c: CGContext, at p: CGPoint, scale s: CGFloat, pressed: Bool) {
    // macOS 箭头（尖端在 p）
    let k = s * (pressed ? 0.86 : 1), path = CGMutablePath()
    for (i, q) in [(0.0, 0.0), (0, 16.5), (3.9, 12.9), (6.6, 19.2), (9.4, 18.0), (6.8, 11.9), (12.0, 11.9)].enumerated() {
        let pt = CGPoint(x: p.x + CGFloat(q.0) * k, y: p.y - CGFloat(q.1) * k)
        if i == 0 { path.move(to: pt) } else { path.addLine(to: pt) }
    }
    path.closeSubpath()
    c.saveGState()
    c.setShadow(offset: CGSize(width: 0, height: -2 * s), blur: 5 * s, color: CGColor(gray: 0, alpha: 0.32))
    c.setLineWidth(2.2 * s); c.setLineJoin(.round); c.setStrokeColor(CGColor(gray: 1, alpha: 1)); c.addPath(path); c.strokePath()
    c.restoreGState()
    c.setFillColor(CGColor(gray: 0.08, alpha: 1)); c.addPath(path); c.fillPath()
}

func ripple(_ c: CGContext, at p: CGPoint, _ x: Double, scale s: CGFloat) {
    for (delay, size) in [(0.0, 24.0), (0.2, 16.0)] {
        let u = (x - delay) / (1 - delay)
        guard u > 0, u < 1 else { continue }
        let r = CGFloat(4 + size * easeOut(u)) * s, a = CGFloat(0.6 * (1 - u)), box = CGRect(x: p.x - r, y: p.y - r, width: 2 * r, height: 2 * r)
        c.setFillColor(rgb(vermilion, a * 0.22)); c.fillEllipse(in: box)
        c.setStrokeColor(rgb(vermilion, a)); c.setLineWidth(2 * s); c.strokeEllipse(in: box)
    }
}

/// 宋体；西文用 Baskerville，缺字时回到宋体
func text(_ s: String, size: CGFloat, color: CGColor, latin: Bool = false) -> CTLine {
    let song = CTFontDescriptorCreateWithNameAndSize("STSongti-SC-Bold" as CFString, size)
    let font = latin
        ? CTFontCreateWithFontDescriptor(CTFontDescriptorCreateWithAttributes([kCTFontNameAttribute: "Baskerville-SemiBold", kCTFontCascadeListAttribute: [song]] as CFDictionary), size * 1.06, nil)
        : CTFontCreateWithFontDescriptor(song, size, nil)
    return CTLineCreateWithAttributedString(NSAttributedString(string: s, attributes: [.init(kCTFontAttributeName as String): font, .init(kCTForegroundColorAttributeName as String): color]))
}

/// 朱印：白文，四角略圆，微微歪一点
func seal(_ c: CGContext, _ s: String, center p: CGPoint, side: CGFloat, alpha: CGFloat = 1, scale k: CGFloat = 1, tilt: CGFloat = -0.035) {
    guard alpha > 0.001 else { return }
    let t = text(s, size: side * (s.count > 1 ? 0.42 : 0.66), color: rgb("#FBF3E6")), b = CTLineGetBoundsWithOptions(t, .useGlyphPathBounds)
    c.saveGState()
    c.translateBy(x: p.x, y: p.y); c.rotate(by: tilt); c.scaleBy(x: k, y: k); c.setAlpha(alpha)
    c.beginTransparencyLayer(auxiliaryInfo: nil)
    let box = CGRect(x: -side / 2, y: -side / 2, width: side, height: side)
    c.setFillColor(rgb(vermilion)); c.addPath(CGPath(roundedRect: box, cornerWidth: side * 0.15, cornerHeight: side * 0.15, transform: nil)); c.fillPath()
    c.setStrokeColor(rgb("#FBF3E6", 0.75)); c.setLineWidth(side * 0.03)
    c.addPath(CGPath(roundedRect: box.insetBy(dx: side * 0.085, dy: side * 0.085), cornerWidth: side * 0.09, cornerHeight: side * 0.09, transform: nil)); c.strokePath()
    c.textPosition = CGPoint(x: -b.midX, y: -b.midY); CTLineDraw(t, c)
    c.endTransparencyLayer()
    c.restoreGState()
}

struct Caption { var from: Double, to: Double, text: String, step: Int }

/// 窗口下方的字幕：印章盖下来，字从左到右显出来
func draw(_ cap: Caption, _ c: CGContext, at t: Double, center: CGPoint, width: CGFloat, size: CGFloat, latin: Bool) {
    let a = t - cap.from, out = CGFloat(easeOut((cap.to - t) / 0.28))
    guard a >= 0, out > 0.001 else { return }
    var s = size, line = text(cap.text, size: s, color: rgb(ink), latin: latin)
    let natural = CTLineGetTypographicBounds(line, nil, nil, nil) + Double(size * 1.9)
    if natural > Double(width) { s = size * width / CGFloat(natural); line = text(cap.text, size: s, color: rgb(ink), latin: latin) }
    let w = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil)), b = CTLineGetBoundsWithOptions(text("国Hg", size: s, color: rgb(ink)), .useGlyphPathBounds)
    let side = s * 1.36, gap = s * 0.52, x0 = center.x - (side + gap + w) / 2
    // 印章：0.26 秒盖下来，带一点回弹
    let x = min(1, a / 0.26), back = 1 + 2.1 * pow(x - 1, 3) + 1.1 * pow(x - 1, 2)
    let digits = latin ? "\(cap.step)" : String(Array("一二三四五六七八九")[max(0, min(8, cap.step - 1))])
    seal(c, digits, center: CGPoint(x: x0 + side / 2, y: center.y), side: side, alpha: CGFloat(min(1, a / 0.1)) * out, scale: CGFloat(1.7 - 0.7 * back))
    // 字：一道软边从左扫到右
    let p = easeInOut((a - 0.12) / 0.6), soft = s * 3, edge = x0 + side + gap - soft + (w + soft * 2) * CGFloat(p)
    guard p > 0 else { return }
    c.saveGState(); c.setAlpha(out)
    c.beginTransparencyLayer(auxiliaryInfo: nil)
    c.textPosition = CGPoint(x: x0 + side + gap, y: center.y - b.midY); CTLineDraw(line, c)
    if p < 1 {
        c.setBlendMode(.destinationIn)
        c.drawLinearGradient(CGGradient(colorsSpace: sRGB, colors: [rgb("#000000"), rgb("#000000", 0)] as CFArray, locations: [0, 1])!,
                             start: CGPoint(x: edge - soft, y: 0), end: CGPoint(x: edge, y: 0), options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    }
    c.endTransparencyLayer()
    c.restoreGState()
}

func write(_ img: CGImage, _ path: String) {
    let url = URL(fileURLWithPath: path)
    try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    let d = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(d, img, nil); CGImageDestinationFinalize(d)
}

// MARK: 动图

struct Cam { var at: Double, center: CGPoint?, zoom: Double, dur: Double }

final class Scene {
    let take: Take, view: CGRect
    var segments: [(from: Double, to: Double)] = []
    var cams: [Cam] = []
    var captions: [Caption] = []
    private var cache: (pts: Double, cam: CGRect, img: CGImage)?

    init(_ js: [String: Any], _ map: [String: String]?) {
        let take = Take(js["scene"] as? String ?? "")
        self.take = take
        view = (js["view"] as? [Double]).map { CGRect(x: $0[0], y: $0[1], width: $0[2], height: $0[3]) } ?? CGRect(origin: .zero, size: take.size)
        segments = (js["segments"] as? [[String: Any]] ?? [["from": "begin", "to": "finish"]]).map {
            let a = take.time($0["from"])
            return (a, ($0["keep"] as? Double).map { a + $0 } ?? take.time($0["to"]))
        }
        cams = (js["camera"] as? [[String: Any]] ?? []).map {
            Cam(at: take.time($0["at"]), center: ($0["center"] as? [Double]).map { CGPoint(x: $0[0], y: $0[1]) }, zoom: $0["zoom"] as? Double ?? 1, dur: $0["dur"] as? Double ?? 0.9)
        }.sorted { $0.at < $1.at }
        captions = (js["captions"] as? [[String: Any]] ?? []).enumerated().map { i, c in
            let zh = c["text"] as? String ?? ""
            if let map, map[zh] == nil { fail("对照表里缺少字幕：\(zh)") }
            return Caption(from: take.time(c["from"]), to: take.time(c["to"]), text: map?[zh] ?? zh, step: i + 1)
        }
    }

    /// 时刻 t 镜头看到的范围（窗口点）
    func camera(_ t: Double) -> CGRect {
        let mid = CGPoint(x: view.midX, y: view.midY)
        var c = mid, z = 1.0
        for k in cams {
            let to = k.center ?? mid
            if t >= k.at + k.dur { c = to; z = k.zoom; continue }
            if t > k.at {
                let x = easeInOut((t - k.at) / k.dur)
                c = CGPoint(x: c.x + (to.x - c.x) * x, y: c.y + (to.y - c.y) * x)
                z = exp(log(z) + (log(k.zoom) - log(z)) * x)
            }
            break
        }
        let w = view.width / z, h = view.height / z
        return CGRect(x: min(max(c.x - w / 2, view.minX), view.maxX - w), y: min(max(c.y - h / 2, view.minY), view.maxY - h), width: w, height: h)
    }

    func content(_ t: Double, _ cam: CGRect, _ size: CGSize) -> CGImage? {
        if let c = cache, c.cam == cam, let (pts, _) = take.src.frame(at: t), pts == c.pts { return c.img }
        guard let r = take.image(at: t, cam, size) else { return cache?.img }
        cache = (r.pts, cam, r.img)
        return r.img
    }
}

func render(_ js: [String: Any], map: [String: String]?, poster: String?) {
    let scene = Scene(js, map), W = CGFloat(js["width"] as? Double ?? 1440), u = W / 1440, latin = map != nil
    let pad = (46 * u).rounded(), foot = (scene.captions.isEmpty ? 46 : 104) * u
    let dw = W - 2 * pad, dh = (dw * scene.view.height / scene.view.width).rounded()
    let size = CGSize(width: W, height: ((pad + dh + foot) / 2).rounded() * 2)
    let box = CGRect(x: pad, y: size.height - pad - dh, width: dw, height: dh)
    // 整个窗口入画时圆角和真实窗口一致；只取一部分时用小圆角
    let whole = scene.view.width > scene.take.size.width - 2
    let radius = whole ? windowRadius * dw / scene.view.width : 10 * u
    let fps = js["fps"] as? Double ?? 30, fade = js["transition"] as? Double ?? 0.35, hold = js["finalHold"] as? Double ?? 1.6, loop = js["loopFade"] as? Double ?? 0.5
    let back = paper(size, unit: u)

    func frame(_ t: Double) -> CGContext {
        let c = canvas(size), cam = scene.camera(t)
        c.draw(back, in: CGRect(origin: .zero, size: size))
        window(c, box, radius: radius, unit: u) {
            if let img = scene.content(t, cam, CGSize(width: dw, height: dh)) { c.draw(img, in: box) }
            guard let p = scene.take.pointer(t) else { return }
            let s = dw / cam.width, q = CGPoint(x: box.minX + (p.p.x - cam.minX) * s, y: box.maxY - (p.p.y - cam.minY) * s)
            let k = 1.35 * u * CGFloat(pow(Double(scene.take.size.width / cam.width), 0.45))
            if let r = p.ripple { ripple(c, at: q, r, scale: k) }
            c.saveGState(); c.setAlpha(CGFloat(p.alpha)); c.beginTransparencyLayer(auxiliaryInfo: nil)
            arrow(c, at: q, scale: k, pressed: p.pressed)
            c.endTransparencyLayer(); c.restoreGState()
        }
        for cap in scene.captions where t >= cap.from && t <= cap.to {
            draw(cap, c, at: t, center: CGPoint(x: W / 2, y: foot * 0.5), width: W - 150 * u, size: 33 * u, latin: latin)
        }
        return c
    }

    // 输出：相同的画面合并成一帧，只延长时间
    let out = FileHandle.standardOutput, w = Int(size.width), h = Int(size.height)
    out.write(Data("{\"w\": \(w), \"h\": \(h), \"fps\": \(fps)}\n".utf8))
    var kept: Data?, keptMs = 0, clock = 0.0, sent = 0, frames = 0
    func flush() {
        guard let d = kept else { return }
        var ms = UInt32(keptMs).littleEndian
        out.write(Data(bytes: &ms, count: 4)); out.write(d)
        frames += 1
    }
    func emit(_ c: CGContext, _ seconds: Double) {
        var d = Data(count: w * h * 3)
        d.withUnsafeMutableBytes { p in
            var a = vImage_Buffer(data: c.data!, height: vImagePixelCount(h), width: vImagePixelCount(w), rowBytes: c.bytesPerRow)
            var b = vImage_Buffer(data: p.baseAddress!, height: vImagePixelCount(h), width: vImagePixelCount(w), rowBytes: w * 3)
            vImageConvert_RGBA8888toRGB888(&a, &b, vImage_Flags(kvImageNoFlags))
        }
        clock += seconds
        let total = Int((clock * 1000).rounded()), ms = total - sent
        sent = total
        if kept == d { keptMs += ms } else { flush(); kept = d; keptMs = ms }
    }

    var first: CGImage?, last: CGImage?
    for (i, seg) in scene.segments.enumerated() {
        let cut = i > 0 && abs(seg.from - scene.segments[i - 1].to) > 0.01, n = max(1, Int(((seg.to - seg.from) * fps).rounded())), before = last
        for k in 0..<n {
            let o = Double(k) / fps, c = frame(seg.from + o)
            if cut, o < fade, let before {      // 剪辑处：上一段最后一帧淡出
                c.saveGState(); c.setAlpha(CGFloat(1 - easeInOut(o / fade))); c.draw(before, in: CGRect(origin: .zero, size: size)); c.restoreGState()
            }
            if first == nil { first = c.makeImage() }
            if k == n - 1 { last = c.makeImage() }
            emit(c, 1 / fps)
        }
    }
    if let first, let last {
        if let poster { write(last, poster) }
        let c = canvas(size); c.draw(last, in: CGRect(origin: .zero, size: size)); emit(c, hold)
        let m = max(1, Int((loop * fps).rounded()))
        for i in 1..<max(2, m) {
            let c = canvas(size)
            c.draw(last, in: CGRect(origin: .zero, size: size)); c.setAlpha(CGFloat(easeInOut(Double(i) / Double(m)))); c.draw(first, in: CGRect(origin: .zero, size: size))
            emit(c, 1 / fps)
        }
    }
    flush()
    say(String(format: "%d×%d，%.1f 秒，%d 帧", w, h, clock, frames))
}

// MARK: 静态图

func stills(_ js: [String: Any], to dir: String) {
    let take = Take(js["scene"] as? String ?? "stills"), all = CGRect(origin: .zero, size: take.size)
    func rect(_ v: Any?) -> CGRect { (v as? [Double]).map { CGRect(x: $0[0], y: $0[1], width: $0[2], height: $0[3]) } ?? all }
    let items = js["items"] as? [[String: Any]] ?? []
    // 录像只能从头往后读：先按时间顺序把要用的画面取出来
    var shots: [String: CGImage] = [:]
    for name in Set(items.flatMap { ($0["shots"] as? [String]) ?? [] }).sorted(by: { take.time($0) < take.time($1) }) {
        shots[name] = take.image(at: take.time(name), all, CGSize(width: all.width * take.scale, height: all.height * take.scale))?.img
    }
    for item in items {
        guard let name = item["name"] as? String, let list = item["shots"] as? [String] else { continue }
        let W = CGFloat(item["width"] as? Double ?? 1600), u = W / 1600, pad = (item["pad"] as? Double).map { CGFloat($0) * u } ?? 52 * u, crop = rect(item["crop"])
        let labels = item["labels"] as? [String] ?? [], whole = crop == all
        func part(_ s: String) -> CGImage? { shots[s]?.cropping(to: CGRect(x: crop.minX * take.scale, y: crop.minY * take.scale, width: crop.width * take.scale, height: crop.height * take.scale)) }
        let split = item["layout"] as? String == "split", cols = split ? 1 : max(1, Int(item["columns"] as? Double ?? 1)), rows = split ? 1 : (list.count + cols - 1) / cols, gap = 34 * u
        let cw = ((W - 2 * pad - CGFloat(cols - 1) * gap) / CGFloat(cols)).rounded(), ch = (cw * crop.height / crop.width).rounded()
        let size = CGSize(width: W, height: ((2 * pad + CGFloat(rows) * ch + CGFloat(rows - 1) * gap) / 2).rounded() * 2)
        let c = canvas(size), r = whole ? windowRadius * cw / all.width : 12 * u
        c.interpolationQuality = .high
        c.draw(paper(size, unit: u), in: CGRect(origin: .zero, size: size))
        if split {
            // 左上一半是第一张，右下一半是第二张，中间斜着分开
            let box = CGRect(x: pad, y: pad, width: cw, height: ch), lean = ch * 0.22
            window(c, box, radius: r, unit: u) {
                if let a = part(list[0]) { c.draw(a, in: box) }
                let p = CGMutablePath()
                p.addLines(between: [CGPoint(x: box.midX + lean, y: box.maxY), CGPoint(x: box.maxX, y: box.maxY), CGPoint(x: box.maxX, y: box.minY), CGPoint(x: box.midX - lean, y: box.minY)]); p.closeSubpath()
                c.saveGState(); c.addPath(p); c.clip()
                if let b = part(list[1]) { c.draw(b, in: box) }
                c.restoreGState()
                c.setStrokeColor(rgb("#F3E8D2", 0.9)); c.setLineWidth(3 * u)
                c.strokeLineSegments(between: [CGPoint(x: box.midX + lean, y: box.maxY), CGPoint(x: box.midX - lean, y: box.minY)])
            }
        } else {
            for (i, s) in list.enumerated() {
                let box = CGRect(x: pad + CGFloat(i % cols) * (cw + gap), y: size.height - pad - ch - CGFloat(i / cols) * (ch + gap), width: cw, height: ch)
                window(c, box, radius: r, unit: u) { if let img = part(s) { c.draw(img, in: box) } }
                if labels.indices.contains(i) { seal(c, labels[i], center: CGPoint(x: box.maxX - 40 * u, y: box.maxY - 42 * u), side: 46 * u) }
            }
        }
        write(c.makeImage()!, "\(dir)/\(name).png")
        say("\(name)：\(Int(size.width))×\(Int(size.height))")
    }
}

// MARK: 命令

setvbuf(stdout, nil, _IONBF, 0)
let args = CommandLine.arguments
func option(_ name: String) -> String? { args.firstIndex(of: name).flatMap { $0 + 1 < args.count ? args[$0 + 1] : nil } }
guard args.count >= 3 else { fail("用法：compose frames|sheet|render|stills …（见文件开头）") }

switch args[1] {
case "frames":
    let take = Take(args[2])
    print(String(format: "时长 %.2f 秒，%d×%d", take.src.duration, Int(take.src.pixelSize.width), Int(take.src.pixelSize.height)))
    for (t, name) in args[4...].map({ (take.time($0), $0) }).sorted(by: { $0.0 < $1.0 }) {
        guard let r = take.image(at: t, CGRect(origin: .zero, size: take.size), take.size) else { continue }
        let path = "\(args[3])/\(String(format: "%07.2f", t)) \(name.replacingOccurrences(of: ":", with: "_")).png"
        write(r.img, path)
        print(path)
    }
case "sheet":
    let take = Take(args[2]), step = args.count > 4 ? Double(args[4]) ?? 1 : 1, from = args.count > 5 ? take.time(args[5]) : 0, to = args.count > 6 ? take.time(args[6]) : take.src.duration
    let times = Array(stride(from: max(0, from), through: to, by: step)), cols = 4, cw: CGFloat = 480, ch = (cw * take.size.height / take.size.width).rounded()
    let c = canvas(CGSize(width: cw * CGFloat(cols), height: ch * CGFloat((times.count + cols - 1) / cols)))
    for (i, t) in times.enumerated() {
        guard let r = take.image(at: t, CGRect(origin: .zero, size: take.size), CGSize(width: cw, height: ch)) else { continue }
        let o = CGPoint(x: CGFloat(i % cols) * cw, y: CGFloat(c.height) - CGFloat(i / cols + 1) * ch)
        c.draw(r.img, in: CGRect(x: o.x, y: o.y, width: cw, height: ch))
        if let p = take.pointer(t) { arrow(c, at: CGPoint(x: o.x + p.p.x * cw / take.size.width, y: o.y + ch - p.p.y * cw / take.size.width), scale: 0.8, pressed: p.pressed) }
        let l = text(String(format: "%.1f", t), size: 17, color: rgb("#FFFFFF"))
        c.setFillColor(rgb("#000000", 0.6)); c.fill(CGRect(x: o.x, y: o.y, width: 54, height: 24))
        c.textPosition = CGPoint(x: o.x + 6, y: o.y + 6); CTLineDraw(l, c)
    }
    write(c.makeImage()!, args[3])
    for e in take.events { print(String(format: "%7.2f  %@", e.t, e.name)) }
case "render":
    guard let js = json(args[2]) else { fail("读不了 \(args[2])") }
    render(js, map: option("--map").map { json($0) as? [String: String] ?? [:] }, poster: option("--poster"))
case "stills":
    guard let js = json(args[2]), args.count > 3 else { fail("用法：compose stills <stills.json> <输出目录>") }
    stills(js, to: args[3])
default:
    fail("用法：compose frames|sheet|render|stills …（见文件开头）")
}
