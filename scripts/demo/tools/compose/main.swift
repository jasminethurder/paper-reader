// 把窗口录像合成为 README 演示动图（GIF，可选 MP4）：
// - 剪辑：只保留需要的片段，等待的部分剪掉，剪辑处淡入淡出；
// - 镜头：按关键帧平滑推近 / 拉远到正在操作的位置；
// - 窗口放在柔和的渐变背景上，带圆角和阴影；
// - 合成光标（弧线移动、按下、点击波纹）和窗口下方带步骤编号的字幕；
// - 结尾淡回第一帧，循环播放没有跳变。
// 用法：
//   compose frames <video.mp4> <outdir> <t1> [t2 ...]          导出录像在指定时刻的画面（定坐标、对时间用）
//   compose render <scene.json> [--map map.json] [--out out.gif]
//                                                               按剧本合成；--map 替换字幕文字（如英文版），--out 改输出的 GIF
// 坐标一律用窗口的“点”（录像是 2 倍像素）。时间写秒数，或事件名加偏移（如 "click:add+0.5"），事件来自演示脚本写的 events.jsonl。
import AVFoundation
import CoreImage
import CoreImage.CIFilterBuiltins
import CoreText
import Foundation
import ImageIO
import UniformTypeIdentifiers

let ciContext = CIContext(options: [.useSoftwareRenderer: false, .cacheIntermediates: false])
let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!

func fail(_ s: String) -> Never { FileHandle.standardError.write((s + "\n").data(using: .utf8)!); exit(1) }

// MARK: 读取录像

final class VideoSource {
    let reader: AVAssetReader
    let output: AVAssetReaderTrackOutput
    let duration: Double
    let pixelSize: CGSize
    var pending: (Double, CVPixelBuffer)?
    var current: (Double, CVPixelBuffer)?
    var done = false

    init(url: URL) {
        let asset = AVURLAsset(url: url)
        let sema = DispatchSemaphore(value: 0)
        var track: AVAssetTrack?
        var dur = 0.0
        Task {
            track = try? await asset.loadTracks(withMediaType: .video).first
            dur = (try? await asset.load(.duration).seconds) ?? 0
            sema.signal()
        }
        sema.wait()
        guard let track else { fail("no video track in \(url.path)") }
        let sizeSema = DispatchSemaphore(value: 0)
        var size = CGSize.zero
        Task { size = (try? await track.load(.naturalSize)) ?? .zero; sizeSema.signal() }
        sizeSema.wait()
        pixelSize = size
        duration = dur
        reader = try! AVAssetReader(asset: asset)
        output = AVAssetReaderTrackOutput(track: track, outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
        output.alwaysCopiesSampleData = false
        reader.add(output)
        reader.startReading()
    }

    private func readNext() -> (Double, CVPixelBuffer)? {
        while let sb = output.copyNextSampleBuffer() {
            if let pb = CMSampleBufferGetImageBuffer(sb) {
                return (CMSampleBufferGetPresentationTimeStamp(sb).seconds, pb)
            }
        }
        done = true
        return nil
    }

    /// 时刻 t（秒）显示的那一帧；t 必须单调不减
    func frame(at t: Double) -> (Double, CVPixelBuffer)? {
        if pending == nil && !done { pending = readNext() }
        let start = firstPTS
        while let p = pending, p.0 - start <= t + 1e-6 {
            current = p
            pending = done ? nil : readNext()
        }
        if current == nil { current = pending }
        return current
    }

    lazy var firstPTS: Double = {
        if pending == nil && !done { pending = readNext() }
        return pending?.0 ?? 0
    }()
}

// MARK: 脚本

struct Event { let t: Double; let name: String }

final class Timeline {
    var events: [Event] = []
    var firstWall = 0.0
    var duration = 0.0

    func resolve(_ v: Any?) -> Double {
        if let d = v as? Double { return d }
        if let i = v as? Int { return Double(i) }
        guard let s = v as? String else { return 0 }
        var name = s
        var offset = 0.0
        if let e = events.first(where: { $0.name == s }) { return e.t - firstWall }
        if let r = s.range(of: #"[+-][0-9.]+$"#, options: .regularExpression), s[..<r.lowerBound].count > 0 {
            name = String(s[..<r.lowerBound])
            offset = Double(s[r]) ?? 0
        }
        if name == "end" { return duration + offset }
        if name == "begin" { return offset }
        guard let e = events.first(where: { $0.name == name }) else { fail("unknown event \(name)") }
        return e.t - firstWall + offset
    }
}

// MARK: 剧本

struct Segment { var from: Double; var to: Double; var gifFps: Double? }
struct CamKey { var at: Double; var center: CGPoint?; var zoom: Double; var dur: Double }
struct CursorKey { var at: Double; var pos: CGPoint; var click: Bool; var lead: Double; var hidden: Bool }
struct Caption { var from: Double; var to: Double; var text: String; var step: Int }

func point(_ v: Any?) -> CGPoint? { (v as? [Double]).map { CGPoint(x: $0[0], y: $0[1]) } }

final class Scene {
    let src: VideoSource
    let tl = Timeline()
    let ps: CGFloat                 // 录像像素 / 点
    let view: CGRect                // 镜头拉到最远时看到的范围（窗口点）
    var segments: [Segment] = []
    var camKeys: [CamKey] = []
    var cursorStart: CGPoint?
    var cursorKeys: [CursorKey] = []
    var captions: [Caption] = []
    var cache: (pts: Double, cam: CGRect, img: CGImage)?

    init(_ js: [String: Any]) {
        src = VideoSource(url: URL(fileURLWithPath: js["source"] as! String))
        tl.duration = src.duration
        if let m = (js["meta"] as? String).flatMap({ FileManager.default.contents(atPath: $0) }),
           let mj = try? JSONSerialization.jsonObject(with: m) as? [String: Any] { tl.firstWall = mj["firstFrameWallTime"] as? Double ?? 0 }
        if let ev = js["events"] as? String, let text = try? String(contentsOfFile: ev, encoding: .utf8) {
            for line in text.split(separator: "\n") {
                if let o = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any], let t = o["t"] as? Double, let e = o["e"] as? String {
                    tl.events.append(Event(t: t, name: e))
                }
            }
        }
        ps = src.pixelSize.width / 1440
        view = (js["view"] as? [Double]).map { CGRect(x: $0[0], y: $0[1], width: $0[2], height: $0[3]) }
            ?? CGRect(x: 0, y: 0, width: 1440, height: src.pixelSize.height / ps)
        let tl = self.tl
        segments = (js["segments"] as? [[String: Any]] ?? [["from": "begin", "to": "end"]]).map {
            let from = tl.resolve($0["from"])
            var to = tl.resolve($0["to"])
            if let keep = $0["keep"] as? Double { to = from + keep }      // 等待：只留开头一小段
            return Segment(from: from, to: to, gifFps: $0["gifFps"] as? Double)
        }
        camKeys = (js["camera"] as? [[String: Any]] ?? []).map {
            CamKey(at: tl.resolve($0["at"]), center: point($0["center"]), zoom: $0["zoom"] as? Double ?? 1, dur: $0["dur"] as? Double ?? 0.8)
        }.sorted { $0.at < $1.at }
        let cj = js["cursor"] as? [String: Any] ?? [:]
        cursorStart = point(cj["start"])
        cursorKeys = (cj["keys"] as? [[String: Any]] ?? []).map {
            CursorKey(at: tl.resolve($0["at"]), pos: point($0["pos"]) ?? .zero, click: $0["click"] as? Bool ?? true,
                      lead: $0["lead"] as? Double ?? 0.7, hidden: $0["hidden"] as? Bool ?? false)
        }.sorted { $0.at < $1.at }
        captions = (js["captions"] as? [[String: Any]] ?? []).enumerated().map { i, c in
            Caption(from: tl.resolve(c["from"]), to: tl.resolve(c["to"]), text: c["text"] as? String ?? "", step: i + 1)
        }
    }

    /// 时刻 t 镜头看到的范围（窗口点）
    func camera(_ t: Double) -> CGRect {
        var c = CGPoint(x: view.midX, y: view.midY), z = 1.0
        for k in camKeys {
            let target = k.center ?? CGPoint(x: view.midX, y: view.midY)
            if t >= k.at + k.dur { c = target; z = k.zoom; continue }
            if t > k.at {
                let x = easeInOut((t - k.at) / k.dur)
                c = CGPoint(x: c.x + (target.x - c.x) * x, y: c.y + (target.y - c.y) * x)
                z = exp(log(z) + (log(k.zoom) - log(z)) * x)
            }
            break
        }
        let w = view.width / z, h = view.height / z
        var r = CGRect(x: c.x - w / 2, y: c.y - h / 2, width: w, height: h)
        r.origin.x = min(max(r.minX, view.minX), view.maxX - w)
        r.origin.y = min(max(r.minY, view.minY), view.maxY - h)
        return r
    }

    /// 光标：位置、是否按下、点击波纹进度
    func cursor(_ t: Double) -> (p: CGPoint, pressed: Bool, ripple: Double?)? {
        guard var pos = cursorStart else { return nil }
        var hidden = false
        var ripple: Double?
        var pressed = false
        for k in cursorKeys {
            if t >= k.at {
                pos = k.pos; hidden = k.hidden
                ripple = (k.click && t - k.at < 0.55) ? (t - k.at) / 0.55 : nil
                pressed = k.click && t - k.at < 0.14
                continue
            }
            let start = k.at - k.lead
            if t > start {
                // 弧线移动：二次贝塞尔，控制点在中点的一侧
                let x = easeInOut((t - start) / k.lead)
                let d = CGPoint(x: k.pos.x - pos.x, y: k.pos.y - pos.y)
                let len = max(1, hypot(d.x, d.y))
                let n = CGPoint(x: d.y / len, y: -d.x / len)
                let ctrl = CGPoint(x: (pos.x + k.pos.x) / 2 + n.x * len * 0.16, y: (pos.y + k.pos.y) / 2 + n.y * len * 0.16)
                let a = 1 - x
                pos = CGPoint(x: a * a * pos.x + 2 * a * x * ctrl.x + x * x * k.pos.x, y: a * a * pos.y + 2 * a * x * ctrl.y + x * x * k.pos.y)
                hidden = false
                pressed = k.click && (k.at - t) < 0.06
                ripple = nil
            }
            break
        }
        return hidden ? nil : (pos, pressed, ripple)
    }

    /// 镜头范围内的录像画面，缩放到 size（像素）
    func content(at t: Double, camera cam: CGRect, size: CGSize) -> CGImage? {
        guard let (pts, pb) = src.frame(at: t) else { return cache?.img }
        if let c = cache, c.pts == pts, c.cam == cam { return c.img }
        let ci = CIImage(cvPixelBuffer: pb)
        let crop = CGRect(x: cam.minX * ps, y: ci.extent.height - cam.maxY * ps, width: cam.width * ps, height: cam.height * ps)
        let f = CIFilter.lanczosScaleTransform()
        f.inputImage = ci.cropped(to: crop).transformed(by: CGAffineTransform(translationX: -crop.minX, y: -crop.minY))
        f.scale = Float(size.width / crop.width)
        f.aspectRatio = Float((size.height / crop.height) / (size.width / crop.width))
        guard let out = f.outputImage, let img = ciContext.createCGImage(out, from: CGRect(origin: .zero, size: size), format: .RGBA8, colorSpace: sRGB) else { return cache?.img }
        cache = (pts, cam, img)
        return img
    }
}

// MARK: 绘制

func easeInOut(_ x: Double) -> Double { let x = min(1, max(0, x)); return x < 0.5 ? 4 * x * x * x : 1 - pow(-2 * x + 2, 3) / 2 }
func easeOut(_ x: Double) -> Double { let x = min(1, max(0, x)); return 1 - pow(1 - x, 3) }
func rgb(_ hex: String, _ a: CGFloat = 1) -> CGColor {
    let v = Int(hex.dropFirst(), radix: 16) ?? 0
    return CGColor(srgbRed: CGFloat(v >> 16 & 255) / 255, green: CGFloat(v >> 8 & 255) / 255, blue: CGFloat(v & 255) / 255, alpha: a)
}
let accent = "#5B7CFA"

func drawCursor(_ ctx: CGContext, at p: CGPoint, scale s: CGFloat, pressed: Bool) {
    // macOS 箭头（尖端在 p）
    let pts: [(CGFloat, CGFloat)] = [(0, 0), (0, 16.5), (3.9, 12.9), (6.6, 19.2), (9.4, 18.0), (6.8, 11.9), (12.0, 11.9)]
    let k = s * (pressed ? 0.86 : 1)
    let path = CGMutablePath()
    for (i, q) in pts.enumerated() {
        let pt = CGPoint(x: p.x + q.0 * k, y: p.y - q.1 * k)
        if i == 0 { path.move(to: pt) } else { path.addLine(to: pt) }
    }
    path.closeSubpath()
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -2 * s), blur: 5 * s, color: CGColor(gray: 0, alpha: 0.3))
    ctx.setLineWidth(2.2 * s); ctx.setLineJoin(.round)
    ctx.setStrokeColor(CGColor(gray: 1, alpha: 1))
    ctx.addPath(path); ctx.strokePath()
    ctx.restoreGState()
    ctx.setFillColor(CGColor(gray: 0.08, alpha: 1))
    ctx.addPath(path); ctx.fillPath()
}

func drawRipple(_ ctx: CGContext, at p: CGPoint, progress x: Double, scale s: CGFloat) {
    for (delay, maxR) in [(0.0, 26.0), (0.18, 18.0)] {
        let u = (x - delay) / (1 - delay)
        guard u > 0, u < 1 else { continue }
        let r = CGFloat(4 + maxR * easeOut(u)) * s
        let a = CGFloat(0.55 * (1 - u))
        ctx.setFillColor(rgb(accent, a * 0.28))
        ctx.fillEllipse(in: CGRect(x: p.x - r, y: p.y - r, width: 2 * r, height: 2 * r))
        ctx.setStrokeColor(rgb(accent, a))
        ctx.setLineWidth(2.2 * s)
        ctx.strokeEllipse(in: CGRect(x: p.x - r, y: p.y - r, width: 2 * r, height: 2 * r))
    }
}

func line(_ s: String, font: String, size: CGFloat, color: CGColor) -> CTLine {
    let f = CTFontCreateWithName(font as CFString, size, nil)
    return CTLineCreateWithAttributedString(NSAttributedString(string: s, attributes: [
        .init(kCTFontAttributeName as String): f, .init(kCTForegroundColorAttributeName as String): color]))
}

/// 窗口下方的步骤字幕：编号圆点 + 文字，浮入浮出
func drawCaption(_ ctx: CGContext, _ c: Caption, center: CGPoint, size: CGFloat, alpha: Double, rise: Double) {
    guard alpha > 0.001 else { return }
    let text = line(c.text, font: "PingFangSC-Semibold", size: size, color: rgb("#1D2130"))
    let num = line("\(c.step)", font: "PingFangSC-Semibold", size: size * 0.72, color: CGColor(gray: 1, alpha: 1))
    let tb = CTLineGetBoundsWithOptions(text, []), nb = CTLineGetBoundsWithOptions(num, [])
    let d = size * 1.32, gap = size * 0.5
    let total = d + gap + tb.width
    let y = center.y - CGFloat(rise) * size * 0.45
    let x0 = center.x - total / 2
    ctx.saveGState()
    ctx.setAlpha(CGFloat(alpha))
    let circle = CGRect(x: x0, y: y - d / 2, width: d, height: d)
    ctx.setFillColor(rgb(accent)); ctx.fillEllipse(in: circle)
    ctx.textPosition = CGPoint(x: circle.midX - nb.width / 2 - nb.minX, y: circle.midY - nb.height / 2 - nb.minY)
    CTLineDraw(num, ctx)
    ctx.textPosition = CGPoint(x: x0 + d + gap - tb.minX, y: y - tb.height / 2 - tb.minY)
    CTLineDraw(text, ctx)
    ctx.restoreGState()
}

// MARK: 输出

final class MP4Writer {
    let writer: AVAssetWriter
    let input: AVAssetWriterInput
    let adaptor: AVAssetWriterInputPixelBufferAdaptor
    var n = 0
    let fps: Int32
    init(url: URL, size: CGSize, fps: Int32) {
        try? FileManager.default.removeItem(at: url)
        self.fps = fps
        writer = try! AVAssetWriter(outputURL: url, fileType: .mp4)
        input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: Int(size.width), AVVideoHeightKey: Int(size.height),
            AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: 6_000_000, AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel],
        ])
        adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA, kCVPixelBufferWidthKey as String: Int(size.width), kCVPixelBufferHeightKey as String: Int(size.height)])
        writer.add(input)
        writer.startWriting()
        writer.startSession(atSourceTime: .zero)
    }
    func add(_ img: CGImage) {
        var pb: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, adaptor.pixelBufferPool!, &pb)
        guard let pb else { return }
        CVPixelBufferLockBaseAddress(pb, [])
        let ctx = CGContext(data: CVPixelBufferGetBaseAddress(pb), width: img.width, height: img.height, bitsPerComponent: 8,
                            bytesPerRow: CVPixelBufferGetBytesPerRow(pb), space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: img.width, height: img.height))
        CVPixelBufferUnlockBaseAddress(pb, [])
        while !input.isReadyForMoreMediaData { usleep(2000) }
        adaptor.append(pb, withPresentationTime: CMTime(value: CMTimeValue(n), timescale: fps))
        n += 1
    }
    func finish() {
        input.markAsFinished()
        let s = DispatchSemaphore(value: 0)
        writer.finishWriting { s.signal() }
        s.wait()
    }
}

// MARK: 命令

let args = CommandLine.arguments
guard args.count >= 3 else { fail("usage: compose frames|render ...") }

if args[1] == "frames" {
    let src = VideoSource(url: URL(fileURLWithPath: args[2]))
    let outDir = URL(fileURLWithPath: args[3])
    try? FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
    print(String(format: "duration %.2fs, %dx%d", src.duration, Int(src.pixelSize.width), Int(src.pixelSize.height)))
    for t in args[4...].compactMap(Double.init).sorted() {
        guard let (_, pb) = src.frame(at: t) else { continue }
        let ci = CIImage(cvPixelBuffer: pb)
        let s = 1440 / ci.extent.width
        let img = ciContext.createCGImage(ci.transformed(by: CGAffineTransform(scaleX: s, y: s)), from: CGRect(x: 0, y: 0, width: 1440, height: ci.extent.height * s))!
        let url = outDir.appendingPathComponent(String(format: "t%07.2f.png", t))
        let d = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(d, img, nil); CGImageDestinationFinalize(d)
        print(url.path)
    }
    exit(0)
}

guard args[1] == "render", let data = FileManager.default.contents(atPath: args[2]),
      var js = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { fail("bad script") }

func option(_ name: String) -> String? {
    guard let i = args.firstIndex(of: name), i + 1 < args.count else { return nil }
    return args[i + 1]
}
// --map：按对照表替换字幕文字
if let mapPath = option("--map"), let md = FileManager.default.contents(atPath: mapPath),
   let map = try? JSONSerialization.jsonObject(with: md) as? [String: String] {
    js["captions"] = (js["captions"] as? [[String: Any]])?.map { cap in
        var x = cap
        if let t = cap["text"] as? String { guard let v = map[t] else { fail("--map 缺少字幕：\(t)") }; x["text"] = v }
        return x
    }
}
if let out = option("--out") { js["outGIF"] = out; js.removeValue(forKey: "outMP4") }

// 画布：窗口在上，字幕区在下（CG 坐标原点在左下角）
let probe = Scene(js)
let W = CGFloat(js["width"] as? Double ?? 1080)
let unit = W / 1080
let pad = (26 * unit).rounded()
let captionH = (74 * unit).rounded()
let displayW = W - 2 * pad
let displayH = (displayW * probe.view.height / probe.view.width).rounded()
let canvas = CGSize(width: W, height: ((pad + displayH + captionH) / 2).rounded() * 2)
let display = CGRect(x: pad, y: canvas.height - pad - displayH, width: displayW, height: displayH)
let radius = 11 * unit
let gifFps = js["gifFps"] as? Double ?? 15
let transition = js["transition"] as? Double ?? 0.35
let finalHold = js["finalHold"] as? Double ?? 1.6
let loopFade = js["loopFade"] as? Double ?? 0.5
// 镜头移动、淡入淡出时每帧整屏都在变：这些平滑运动按较低帧率采样，体积能小一半，看起来仍然顺滑
let moveFps = js["moveFps"] as? Double ?? 8

let background: CGImage = {
    let ctx = CGContext(data: nil, width: Int(canvas.width), height: Int(canvas.height), bitsPerComponent: 8, bytesPerRow: 0, space: sRGB,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    let g = CGGradient(colorsSpace: sRGB, colors: [rgb("#E9EEFF"), rgb("#F4EFFC")] as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(g, start: CGPoint(x: 0, y: canvas.height), end: CGPoint(x: canvas.width, y: 0), options: [])
    return ctx.makeImage()!
}()

func newContext() -> CGContext {
    CGContext(data: nil, width: Int(canvas.width), height: Int(canvas.height), bitsPerComponent: 8, bytesPerRow: 0, space: sRGB,
              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
}

/// 画一帧：背景、窗口（镜头范围内的画面）、光标、字幕
func drawFrame(_ scene: Scene, t: Double) -> CGContext {
    let ctx = newContext()
    ctx.draw(background, in: CGRect(origin: .zero, size: canvas))
    let cam = scene.camera(t)
    let windowPath = CGPath(roundedRect: display, cornerWidth: radius, cornerHeight: radius, transform: nil)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -8 * unit), blur: 28 * unit, color: CGColor(srgbRed: 0.2, green: 0.22, blue: 0.45, alpha: 0.22))
    ctx.addPath(windowPath); ctx.setFillColor(CGColor(gray: 1, alpha: 1)); ctx.fillPath()
    ctx.restoreGState()
    if let img = scene.content(at: t, camera: cam, size: CGSize(width: display.width * 1, height: display.height)) {
        ctx.saveGState()
        ctx.addPath(windowPath); ctx.clip()
        ctx.interpolationQuality = .high
        ctx.draw(img, in: display)
        ctx.restoreGState()
    }
    ctx.addPath(windowPath); ctx.setStrokeColor(CGColor(gray: 0, alpha: 0.1)); ctx.setLineWidth(1); ctx.strokePath()
    // 光标（窗口点 → 画布）
    if let c = scene.cursor(t) {
        let s = display.width / cam.width
        let q = CGPoint(x: display.minX + (c.p.x - cam.minX) * s, y: display.maxY - (c.p.y - cam.minY) * s)
        if display.insetBy(dx: -4, dy: -4).contains(q) {
            let zoom = scene.view.width / cam.width
            let cs = unit * 1.25 * CGFloat(pow(Double(zoom), 0.4))
            ctx.saveGState()
            ctx.addPath(windowPath); ctx.clip()
            if let r = c.ripple { drawRipple(ctx, at: q, progress: r, scale: cs) }
            drawCursor(ctx, at: q, scale: cs, pressed: c.pressed)
            ctx.restoreGState()
        }
    }
    // 字幕
    let capSize = 21 * unit
    for cap in scene.captions where t >= cap.from - 0.001 && t <= cap.to + 0.001 {
        let fin = (t - cap.from) / 0.35, fout = (cap.to - t) / 0.3
        let alpha = min(1, easeOut(fin), easeOut(fout))
        drawCaption(ctx, cap, center: CGPoint(x: canvas.width / 2, y: captionH * 0.5), size: capSize, alpha: alpha, rise: 1 - easeOut(fin))
    }
    return ctx
}

/// 按剧本逐帧渲染：sink(上下文, 这一帧显示多久, 这一帧是否可以省略)
func renderAll(fps: Double, _ sink: (CGContext, Double, Bool) -> Void) -> Double {
    let scene = Scene(js)
    var clock = 0.0
    var first: CGImage?
    var previousLast: CGImage?
    let dt = 1 / fps
    for (si, seg) in scene.segments.enumerated() {
        let cut = si > 0 && abs(seg.from - scene.segments[si - 1].to) > 0.01
        let n = max(1, Int(((seg.to - seg.from) * fps).rounded()))
        var lastSlot = -1
        var last: CGImage?
        for i in 0..<n {
            let o = Double(i) * dt
            let ctx = drawFrame(scene, t: seg.from + o)
            // 剪辑处：上一段最后一帧淡出
            if cut, o < transition, let prev = previousLast {
                ctx.saveGState(); ctx.setAlpha(CGFloat(1 - easeInOut(o / transition)))
                ctx.draw(prev, in: CGRect(origin: .zero, size: canvas)); ctx.restoreGState()
            }
            if first == nil { first = ctx.makeImage() }
            // 低帧率采样：片段自己指定的（如滚动），或镜头正在移动、正在淡入淡出
            let t = seg.from + o
            let moving = o > 0 && !scene.camera(t).equalTo(scene.camera(t - dt))
            let lowFps: Double? = (cut && o < transition) || moving ? min(moveFps, seg.gifFps ?? moveFps) : seg.gifFps
            var skippable = false
            if let f = lowFps {
                let slot = Int(o * f + 1e-6)
                skippable = slot == lastSlot
                lastSlot = slot
            } else {
                lastSlot = -1
            }
            sink(ctx, dt, skippable)
            if i == n - 1 { last = ctx.makeImage() }
            clock += dt
        }
        previousLast = last
    }
    // 停留，然后淡回第一帧（循环无跳变）
    if let last = previousLast, let first {
        let ctx = newContext(); ctx.draw(last, in: CGRect(origin: .zero, size: canvas))
        sink(ctx, finalHold, false); clock += finalHold
        let m = max(1, Int((loopFade * min(fps, moveFps)).rounded()))
        for i in 1...m {
            let c = newContext()
            c.draw(last, in: CGRect(origin: .zero, size: canvas))
            c.setAlpha(CGFloat(easeInOut(Double(i) / Double(m))))
            c.draw(first, in: CGRect(origin: .zero, size: canvas))
            sink(c, loopFade / Double(m), false); clock += loopFade / Double(m)
        }
    }
    return clock
}

if let path = js["outMP4"] as? String {
    try? FileManager.default.createDirectory(at: URL(fileURLWithPath: path).deletingLastPathComponent(), withIntermediateDirectories: true)
    let mp4 = MP4Writer(url: URL(fileURLWithPath: path), size: canvas, fps: 30)
    let d = renderAll(fps: 30) { ctx, dur, _ in
        let img = ctx.makeImage()!
        for _ in 0..<max(1, Int((dur * 30).rounded())) { mp4.add(img) }
    }
    mp4.finish()
    print(String(format: "MP4 %@: %.1fs", path, d))
}
if let path = js["outGIF"] as? String {
    try? FileManager.default.createDirectory(at: URL(fileURLWithPath: path).deletingLastPathComponent(), withIntermediateDirectories: true)
    let gif = GIF89(width: Int(canvas.width), height: Int(canvas.height))
    var k = 0
    _ = renderAll(fps: gifFps) { ctx, _, _ in
        if k % 2 == 0 { gif.sample(ctx.data!.assumingMemoryBound(to: UInt8.self), bytesPerRow: ctx.bytesPerRow) }
        k += 1
    }
    gif.buildPalette()
    let d = renderAll(fps: gifFps) { ctx, dur, skippable in
        if skippable { gif.extend(dur); return }
        gif.add(ctx.data!.assumingMemoryBound(to: UInt8.self), bytesPerRow: ctx.bytesPerRow, duration: dur)
    }
    gif.finish(to: URL(fileURLWithPath: path), hold: 0)
    let size = (try? FileManager.default.attributesOfItem(atPath: path)[.size] as? Int) ?? 0
    print(String(format: "GIF %@: %d frames, %.1fs, %dx%d, %.2f MB", path, gif.frames, d, Int(canvas.width), Int(canvas.height), Double(size) / 1e6))
}
