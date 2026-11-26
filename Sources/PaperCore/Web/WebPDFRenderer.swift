import Foundation
import AppKit
import CoreText
import ImageIO

/// 把网页文章排成分页的 PDF（A4）。原文与中文用同一套版式，因此“中文 / 对照”模式也能用于网页报告。
public enum WebPDFRenderer {
    /// - Parameters:
    ///   - translations: 译文（键见 `WebDocument.Item.key`）；nil 表示排原文
    /// - Returns: 页数
    @discardableResult
    public static func render(_ doc: WebDocument, imagesDir: URL, translations: [String: String]? = nil, to url: URL) throws -> Int {
        try FileManager.default.ensureDirectory(url.deletingLastPathComponent())
        let tmp = url.deletingLastPathComponent().appendingPathComponent(".\(url.lastPathComponent).\(UUID().uuidString.prefix(6)).tmp")
        let writer = try Writer(url: tmp, chinese: translations != nil)
        let style = Style(chinese: translations != nil)
        let tr: (String, String) -> String = { key, source in
            guard let t = translations?[key]?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty else { return source }
            return t
        }

        // 标题区
        writer.text(style.attr(tr("title", doc.title), style.title), before: 0)
        if let s = doc.subtitle { writer.text(style.attr(tr("subtitle", s), style.subtitle), before: 6) }
        var metaLine: [String] = []
        if !doc.authors.isEmpty {
            let a = doc.authors.count > 6 ? doc.authors.prefix(6).joined(separator: ", ") + (style.chinese ? " 等" : " et al.") : doc.authors.joined(separator: ", ")
            metaLine.append(a)
        }
        if let d = doc.publishedDate {
            let f = DateFormatter()
            f.locale = Locale(identifier: style.chinese ? "zh_CN" : "en_US")
            f.dateFormat = style.chinese ? "yyyy 年 M 月 d 日" : "MMMM d, yyyy"
            metaLine.append(f.string(from: d))
        }
        if let s = doc.siteName { metaLine.append(s) }
        if !metaLine.isEmpty { writer.text(style.attr(metaLine.joined(separator: "  ·  "), style.meta), before: 10) }
        if let link = URL(string: doc.url) {
            let r = writer.text(style.attr(doc.url, style.link), before: 3)
            for rect in r { writer.link(link, rect: rect) }
        }
        writer.rule(before: 12, after: 6)

        for (i, b) in doc.blocks.enumerated() {
            let ref = b.isReference
            switch b.k {
            case "h":
                let level = b.level ?? 2
                let font = level <= 2 ? style.h2 : (level == 3 ? style.h3 : style.h4)
                writer.text(style.attr(tr("t\(i)", b.text ?? ""), font), before: level <= 2 ? 16 : 11, keepWithNext: 40)
            case "p":
                writer.text(style.attr(ref ? (b.text ?? "") : tr("t\(i)", b.text ?? ""), ref ? style.small : style.body), before: ref ? 3 : 6)
            case "li":
                let t = ref ? (b.text ?? "") : tr("t\(i)", b.text ?? "")
                writer.text(style.attr("•\t" + t, ref ? style.smallList : style.list), before: ref ? 2 : 3)
            case "quote":
                writer.text(style.attr(tr("t\(i)", b.text ?? ""), style.quote), before: 8)
            case "code":
                writer.text(style.attr(b.text ?? "", style.code), before: 6)
            case "table":
                if let c = b.caption, !c.isEmpty { writer.text(style.attr(tr("c\(i)", c), style.caption), before: 8, keepWithNext: 30) }
                writer.text(style.attr(b.text ?? "", style.table), before: 4)
            case "fig":
                figure(b, index: i, writer: writer, style: style, imagesDir: imagesDir, tr: tr)
            default:
                if let t = b.text, !t.isEmpty { writer.text(style.attr(t, style.body), before: 6) }
            }
        }
        let pages = writer.finish()
        if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
        try FileManager.default.moveItem(at: tmp, to: url)
        return pages
    }

    private static func figure(_ b: WebDocument.Block, index i: Int, writer: Writer, style: Style, imagesDir: URL,
                               tr: (String, String) -> String) {
        let online = b.video ?? b.link
        if let name = b.image, let image = loadImage(imagesDir.appendingPathComponent(name)) {
            let rect = writer.image(image, before: 10, playBadge: b.video != nil)
            if let rect, let online, let u = URL(string: online) { writer.link(u, rect: rect) }
        } else if let online, let u = URL(string: online) {
            // 交互式图表、没有封面的视频：放一个可以点击的占位框
            let label = b.video != nil ? (style.chinese ? "▶︎ 视频（点击在浏览器中观看）" : "▶︎ Video (click to watch online)")
                                       : (style.chinese ? "交互式图表（点击在浏览器中查看）" : "Interactive figure (click to open online)")
            if let rect = writer.placeholder(style.attr(label, style.placeholder), before: 10) { writer.link(u, rect: rect) }
        }
        if let c = b.caption, !c.isEmpty {
            writer.text(style.attr(b.isReference ? c : tr("c\(i)", c), style.caption), before: 5)
        }
    }

    /// 读取图片并缩小到适合放进 PDF 的尺寸（避免文件过大）
    static func loadImage(_ url: URL) -> CGImage? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: 1800,
            kCGImageSourceCreateThumbnailWithTransform: true,
        ]
        return CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary)
    }

    // MARK: 样式

    struct Font {
        let font: CTFont
        let color: CGColor
        let lineHeight: CGFloat
        let indent: CGFloat
        let alignment: NSTextAlignment
        var listIndent: CGFloat = 0
    }

    struct Style {
        let chinese: Bool
        let title, subtitle, meta, link, h2, h3, h4, body, small, list, smallList, quote, code, table, caption, placeholder: Font

        init(chinese: Bool) {
            self.chinese = chinese
            func f(_ names: [String], _ size: CGFloat) -> CTFont {
                for n in names {
                    let font = CTFontCreateWithName(n as CFString, size, nil)
                    if (CTFontCopyPostScriptName(font) as String) == n { return font }
                }
                return CTFontCreateWithName(names.last! as CFString, size, nil)
            }
            let ink = CGColor(gray: 0.08, alpha: 1)
            let gray = CGColor(gray: 0.38, alpha: 1)
            let blue = CGColor(red: 0.16, green: 0.36, blue: 0.82, alpha: 1)
            let sans = chinese ? ["PingFangSC-Regular", "HelveticaNeue"] : ["HelveticaNeue", "Helvetica"]
            let sansBold = chinese ? ["PingFangSC-Semibold", "HelveticaNeue-Bold"] : ["HelveticaNeue-Bold", "Helvetica-Bold"]
            let serif = chinese ? ["STSongti-SC-Regular", "Songti SC", "PingFangSC-Regular"] : ["Charter-Roman", "Georgia", "TimesNewRomanPSMT"]
            let serifItalic = chinese ? ["STKaiti-SC-Regular", "Kaiti SC", "STSongti-SC-Regular"] : ["Charter-Italic", "Georgia-Italic", "TimesNewRomanPS-ItalicMT"]
            let lh: CGFloat = chinese ? 1.5 : 1.28
            let body: CGFloat = chinese ? 10.5 : 10.5
            title = Font(font: f(sansBold, 20), color: ink, lineHeight: 1.2, indent: 0, alignment: .left)
            subtitle = Font(font: f(sans, 12.5), color: gray, lineHeight: 1.3, indent: 0, alignment: .left)
            meta = Font(font: f(sans, 9), color: gray, lineHeight: 1.3, indent: 0, alignment: .left)
            link = Font(font: f(sans, 8.5), color: blue, lineHeight: 1.3, indent: 0, alignment: .left)
            h2 = Font(font: f(sansBold, 14), color: ink, lineHeight: 1.25, indent: 0, alignment: .left)
            h3 = Font(font: f(sansBold, 11.5), color: ink, lineHeight: 1.25, indent: 0, alignment: .left)
            h4 = Font(font: f(sansBold, 10.5), color: ink, lineHeight: 1.25, indent: 0, alignment: .left)
            self.body = Font(font: f(serif, body), color: ink, lineHeight: lh, indent: 0, alignment: .justified)
            small = Font(font: f(sans, 8), color: gray, lineHeight: 1.3, indent: 0, alignment: .left)
            list = Font(font: f(serif, body), color: ink, lineHeight: lh, indent: 0, alignment: .left, listIndent: 14)
            smallList = Font(font: f(sans, 8), color: gray, lineHeight: 1.3, indent: 0, alignment: .left, listIndent: 12)
            quote = Font(font: f(serifItalic, body), color: gray, lineHeight: lh, indent: 18, alignment: .left)
            code = Font(font: f(["Menlo-Regular", "Courier"], 7.5), color: ink, lineHeight: 1.25, indent: 6, alignment: .left)
            table = Font(font: f(["Menlo-Regular", "Courier"], 7), color: ink, lineHeight: 1.3, indent: 0, alignment: .left)
            caption = Font(font: f(sans, 8.5), color: gray, lineHeight: 1.35, indent: 0, alignment: .left)
            placeholder = Font(font: f(sans, 9.5), color: blue, lineHeight: 1.3, indent: 0, alignment: .center)
        }

        func attr(_ s: String, _ font: Font) -> NSAttributedString {
            let p = NSMutableParagraphStyle()
            p.lineHeightMultiple = font.lineHeight
            p.alignment = font.alignment
            p.headIndent = font.indent + font.listIndent
            p.firstLineHeadIndent = font.indent
            p.tailIndent = font.indent > 0 ? -font.indent : 0
            if font.listIndent > 0 { p.tabStops = [NSTextTab(textAlignment: .left, location: font.indent + font.listIndent)] }
            p.lineBreakMode = .byWordWrapping
            return NSAttributedString(string: s, attributes: [
                NSAttributedString.Key(kCTFontAttributeName as String): font.font,
                NSAttributedString.Key(kCTForegroundColorAttributeName as String): font.color,
                .paragraphStyle: p,
            ])
        }
    }

    // MARK: 排版

    final class Writer {
        let ctx: CGContext
        let page = CGRect(x: 0, y: 0, width: 595.28, height: 841.89)
        let margin = (top: CGFloat(64), bottom: CGFloat(66), left: CGFloat(66), right: CGFloat(66))
        let chinese: Bool
        /// 当前页已用到的位置（自上而下）
        var y: CGFloat = 0
        var pageOpen = false
        var pageCount = 0

        init(url: URL, chinese: Bool) throws {
            var box = page
            guard let c = CGContext(url as CFURL, mediaBox: &box, nil) else { throw CocoaError(.fileWriteUnknown) }
            ctx = c
            self.chinese = chinese
        }

        var width: CGFloat { page.width - margin.left - margin.right }
        var bottom: CGFloat { page.height - margin.bottom }

        func newPage() {
            if pageOpen { endPage() }
            ctx.beginPDFPage(nil)
            ctx.textMatrix = .identity
            pageOpen = true
            pageCount += 1
            y = margin.top
        }

        func endPage() {
            // 页码
            let n = NSAttributedString(string: "\(pageCount)", attributes: [
                NSAttributedString.Key(kCTFontAttributeName as String): CTFontCreateWithName("HelveticaNeue" as CFString, 8.5, nil),
                NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: 0.5, alpha: 1),
            ])
            let line = CTLineCreateWithAttributedString(n)
            let w = CTLineGetTypographicBounds(line, nil, nil, nil)
            ctx.textPosition = CGPoint(x: (page.width - CGFloat(w)) / 2, y: 34)
            CTLineDraw(line, ctx)
            ctx.endPDFPage()
            pageOpen = false
        }

        func ensurePage() { if !pageOpen { newPage() } }

        /// 排一段文字，可以跨页。返回每一页上占用的区域（PDF 坐标）
        @discardableResult
        func text(_ s: NSAttributedString, before: CGFloat, keepWithNext: CGFloat = 0) -> [CGRect] {
            guard s.length > 0 else { return [] }
            ensurePage()
            if y > margin.top { y += before }
            let fs = CTFramesetterCreateWithAttributedString(s)
            // 标题后面至少留几行，否则整体移到下一页
            if keepWithNext > 0 {
                let need = CTFramesetterSuggestFrameSizeWithConstraints(fs, CFRange(), nil, CGSize(width: width, height: .greatestFiniteMagnitude), nil).height
                if y + need + keepWithNext > bottom && y > margin.top { newPage() }
            }
            var rects: [CGRect] = []
            var start = 0
            while start < s.length {
                var avail = bottom - y
                if avail < 14 { newPage(); avail = bottom - y }
                var fit = CFRange()
                let size = CTFramesetterSuggestFrameSizeWithConstraints(fs, CFRange(location: start, length: 0), nil, CGSize(width: width, height: avail), &fit)
                if fit.length == 0 {
                    if y > margin.top { newPage(); continue }
                    break   // 一行都放不下（不应发生）
                }
                let h = ceil(size.height) + 1
                let rect = CGRect(x: margin.left, y: page.height - y - h, width: width, height: h)
                let frame = CTFramesetterCreateFrame(fs, CFRange(location: start, length: fit.length), CGPath(rect: rect, transform: nil), nil)
                CTFrameDraw(frame, ctx)
                rects.append(rect)
                y += h
                start += fit.length
                if start < s.length { newPage() }
            }
            return rects
        }

        /// 插入图片（按宽度缩放，最高占页面的 45%），返回图片区域
        @discardableResult
        func image(_ img: CGImage, before: CGFloat, playBadge: Bool) -> CGRect? {
            ensurePage()
            if y > margin.top { y += before }
            let maxH = (page.height - margin.top - margin.bottom) * 0.45
            var w = min(width, CGFloat(img.width) / 2)
            if w < width * 0.6 { w = min(width, max(w, width * 0.6)) }
            var h = w * CGFloat(img.height) / CGFloat(max(1, img.width))
            if h > maxH { h = maxH; w = h * CGFloat(img.width) / CGFloat(max(1, img.height)) }
            if y + h > bottom { newPage() }
            let rect = CGRect(x: margin.left + (width - w) / 2, y: page.height - y - h, width: w, height: h)
            ctx.interpolationQuality = .high
            ctx.draw(img, in: rect)
            if playBadge {
                let r: CGFloat = min(22, h / 4)
                let c = CGPoint(x: rect.midX, y: rect.midY)
                ctx.setFillColor(CGColor(gray: 0, alpha: 0.55))
                ctx.fillEllipse(in: CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r))
                ctx.setFillColor(CGColor(gray: 1, alpha: 0.95))
                ctx.beginPath()
                ctx.move(to: CGPoint(x: c.x - r * 0.35, y: c.y - r * 0.5))
                ctx.addLine(to: CGPoint(x: c.x - r * 0.35, y: c.y + r * 0.5))
                ctx.addLine(to: CGPoint(x: c.x + r * 0.55, y: c.y))
                ctx.closePath()
                ctx.fillPath()
            }
            y += h
            return rect
        }

        /// 浅色圆角框里的一行说明文字
        func placeholder(_ s: NSAttributedString, before: CGFloat) -> CGRect? {
            ensurePage()
            if y > margin.top { y += before }
            let h: CGFloat = 40
            if y + h > bottom { newPage() }
            let rect = CGRect(x: margin.left, y: page.height - y - h, width: width, height: h)
            ctx.setFillColor(CGColor(red: 0.95, green: 0.96, blue: 0.99, alpha: 1))
            ctx.setStrokeColor(CGColor(red: 0.78, green: 0.82, blue: 0.93, alpha: 1))
            let path = CGPath(roundedRect: rect.insetBy(dx: 0.5, dy: 0.5), cornerWidth: 6, cornerHeight: 6, transform: nil)
            ctx.addPath(path)
            ctx.drawPath(using: .fillStroke)
            let line = CTLineCreateWithAttributedString(s)
            let w = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
            ctx.textPosition = CGPoint(x: rect.midX - w / 2, y: rect.midY - 3.5)
            CTLineDraw(line, ctx)
            y += h
            return rect
        }

        func rule(before: CGFloat, after: CGFloat) {
            ensurePage()
            y += before
            ctx.setStrokeColor(CGColor(gray: 0.82, alpha: 1))
            ctx.setLineWidth(0.6)
            ctx.move(to: CGPoint(x: margin.left, y: page.height - y))
            ctx.addLine(to: CGPoint(x: page.width - margin.right, y: page.height - y))
            ctx.strokePath()
            y += after
        }

        func link(_ url: URL, rect: CGRect) {
            ctx.setURL(url as CFURL, for: rect)
        }

        func finish() -> Int {
            ensurePage()
            endPage()
            ctx.closePDF()
            return pageCount
        }
    }
}
