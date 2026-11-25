// 生成应用图标：swift scripts/make_icon.swift <输出目录>
import AppKit

let outDir = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "AppIcon.iconset"
try? FileManager.default.createDirectory(atPath: outDir, withIntermediateDirectories: true)

func draw(size: CGFloat) -> NSImage {
    let img = NSImage(size: NSSize(width: size, height: size))
    img.lockFocus()
    let ctx = NSGraphicsContext.current!.cgContext
    let s = size / 1024.0
    // macOS 图标网格：内容区 824x824，居中
    let inset = 100 * s
    let rect = CGRect(x: inset, y: inset, width: size - 2 * inset, height: size - 2 * inset)
    let radius = 185 * s

    // 阴影
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -10 * s), blur: 30 * s, color: NSColor.black.withAlphaComponent(0.28).cgColor)
    let bg = NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)
    NSColor(srgbRed: 0.36, green: 0.49, blue: 0.98, alpha: 1).setFill()
    bg.fill()
    ctx.restoreGState()

    // 渐变背景
    ctx.saveGState()
    bg.addClip()
    let grad = NSGradient(colors: [
        NSColor(srgbRed: 0.33, green: 0.47, blue: 0.99, alpha: 1),
        NSColor(srgbRed: 0.50, green: 0.40, blue: 0.95, alpha: 1),
        NSColor(srgbRed: 0.62, green: 0.38, blue: 0.90, alpha: 1),
    ])!
    grad.draw(in: rect, angle: -55)
    // 高光
    let glow = NSGradient(colors: [NSColor.white.withAlphaComponent(0.22), NSColor.white.withAlphaComponent(0)])!
    glow.draw(in: NSBezierPath(ovalIn: CGRect(x: rect.minX - 200 * s, y: rect.midY, width: rect.width, height: rect.height)), relativeCenterPosition: .zero)
    ctx.restoreGState()

    // 后面一页（英文）
    func page(_ r: CGRect, angle: CGFloat, alpha: CGFloat) -> NSBezierPath {
        ctx.saveGState()
        ctx.translateBy(x: r.midX, y: r.midY)
        ctx.rotate(by: angle * .pi / 180)
        let p = NSBezierPath(roundedRect: CGRect(x: -r.width / 2, y: -r.height / 2, width: r.width, height: r.height), xRadius: 34 * s, yRadius: 34 * s)
        ctx.setShadow(offset: CGSize(width: 0, height: -8 * s), blur: 24 * s, color: NSColor.black.withAlphaComponent(0.25).cgColor)
        NSColor.white.withAlphaComponent(alpha).setFill()
        p.fill()
        ctx.restoreGState()
        return p
    }

    let backRect = CGRect(x: 250 * s, y: 330 * s, width: 360 * s, height: 460 * s)
    _ = page(backRect, angle: 8, alpha: 0.55)
    // 后页上的 “A” 和文字线
    ctx.saveGState()
    ctx.translateBy(x: backRect.midX, y: backRect.midY)
    ctx.rotate(by: 8 * .pi / 180)
    let aFont = NSFont.systemFont(ofSize: 150 * s, weight: .bold)
    let aStr = NSAttributedString(string: "A", attributes: [.font: aFont, .foregroundColor: NSColor(srgbRed: 0.40, green: 0.42, blue: 0.85, alpha: 0.9)])
    let aSize = aStr.size()
    aStr.draw(at: CGPoint(x: -aSize.width / 2 - 70 * s, y: 40 * s))
    NSColor(srgbRed: 0.40, green: 0.42, blue: 0.85, alpha: 0.45).setFill()
    for k in 0..<4 {
        NSBezierPath(roundedRect: CGRect(x: -130 * s, y: (-30 - CGFloat(k) * 46) * s, width: (k == 3 ? 150 : 260) * s, height: 20 * s), xRadius: 10 * s, yRadius: 10 * s).fill()
    }
    ctx.restoreGState()

    // 前面一页（中文）
    let frontRect = CGRect(x: 420 * s, y: 230 * s, width: 380 * s, height: 480 * s)
    _ = page(frontRect, angle: -6, alpha: 1)
    ctx.saveGState()
    ctx.translateBy(x: frontRect.midX, y: frontRect.midY)
    ctx.rotate(by: -6 * .pi / 180)
    let zhFont = NSFont(name: "PingFangSC-Semibold", size: 210 * s) ?? NSFont.systemFont(ofSize: 210 * s, weight: .semibold)
    let zh = NSAttributedString(string: "文", attributes: [.font: zhFont, .foregroundColor: NSColor(srgbRed: 0.42, green: 0.40, blue: 0.95, alpha: 1)])
    let zs = zh.size()
    zh.draw(at: CGPoint(x: -zs.width / 2, y: -zs.height / 2 + 40 * s))
    NSColor(srgbRed: 0.42, green: 0.40, blue: 0.95, alpha: 0.30).setFill()
    for k in 0..<3 {
        NSBezierPath(roundedRect: CGRect(x: -140 * s, y: (-110 - CGFloat(k) * 44) * s, width: (k == 2 ? 170 : 280) * s, height: 20 * s), xRadius: 10 * s, yRadius: 10 * s).fill()
    }
    ctx.restoreGState()

    // 闪光（AI）
    func sparkle(_ c: CGPoint, _ r: CGFloat) {
        let p = NSBezierPath()
        p.move(to: CGPoint(x: c.x, y: c.y + r))
        p.curve(to: CGPoint(x: c.x + r, y: c.y), controlPoint1: CGPoint(x: c.x + r * 0.12, y: c.y + r * 0.12), controlPoint2: CGPoint(x: c.x + r * 0.12, y: c.y + r * 0.12))
        p.curve(to: CGPoint(x: c.x, y: c.y - r), controlPoint1: CGPoint(x: c.x + r * 0.12, y: c.y - r * 0.12), controlPoint2: CGPoint(x: c.x + r * 0.12, y: c.y - r * 0.12))
        p.curve(to: CGPoint(x: c.x - r, y: c.y), controlPoint1: CGPoint(x: c.x - r * 0.12, y: c.y - r * 0.12), controlPoint2: CGPoint(x: c.x - r * 0.12, y: c.y - r * 0.12))
        p.curve(to: CGPoint(x: c.x, y: c.y + r), controlPoint1: CGPoint(x: c.x - r * 0.12, y: c.y + r * 0.12), controlPoint2: CGPoint(x: c.x - r * 0.12, y: c.y + r * 0.12))
        NSColor(srgbRed: 1, green: 0.85, blue: 0.35, alpha: 1).setFill()
        p.fill()
    }
    sparkle(CGPoint(x: 790 * s, y: 760 * s), 70 * s)
    sparkle(CGPoint(x: 700 * s, y: 830 * s), 32 * s)

    img.unlockFocus()
    return img
}

let sizes: [(String, CGFloat)] = [
    ("icon_16x16.png", 16), ("icon_16x16@2x.png", 32), ("icon_32x32.png", 32), ("icon_32x32@2x.png", 64),
    ("icon_128x128.png", 128), ("icon_128x128@2x.png", 256), ("icon_256x256.png", 256), ("icon_256x256@2x.png", 512),
    ("icon_512x512.png", 512), ("icon_512x512@2x.png", 1024),
]
for (name, px) in sizes {
    let img = draw(size: px)
    guard let tiff = img.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff) else { continue }
    // 确保像素尺寸正确
    rep.size = NSSize(width: px, height: px)
    let png = rep.representation(using: .png, properties: [:])!
    try png.write(to: URL(fileURLWithPath: outDir).appendingPathComponent(name))
}
print("ok")
