import Foundation

/// 从网页中提取出的文章（技术报告、博客等）。由 Resources/web/extract.js 生成，存为 web/page.json
public struct WebDocument: Codable, Sendable {
    public struct Block: Codable, Sendable, Hashable {
        /// h 标题 / p 段落 / li 列表项 / quote 引用 / code 代码 / table 表格 / fig 图片、视频、交互图表
        public var k: String
        public var level: Int?
        public var text: String?
        public var caption: String?
        /// 图片（或视频封面）的网址
        public var img: String?
        public var alt: String?
        /// 视频网址
        public var video: String?
        /// 交互式图表（iframe）等只能在线查看的内容的网址
        public var link: String?
        /// 位于“参考文献 / 引用”章节中（不翻译）
        public var ref: Bool?
        /// 下载到本地后的图片文件名（web/images/ 下）
        public var image: String?

        public init(k: String, level: Int? = nil, text: String? = nil, caption: String? = nil, img: String? = nil,
                    video: String? = nil, link: String? = nil, ref: Bool? = nil, image: String? = nil) {
            self.k = k
            self.level = level
            self.text = text
            self.caption = caption
            self.img = img
            self.video = video
            self.link = link
            self.ref = ref
            self.image = image
        }

        public var isReference: Bool { ref == true }
    }

    public var url: String
    public var title: String
    public var subtitle: String?
    public var authors: [String]
    /// ISO 8601
    public var date: String?
    public var siteName: String?
    public var description: String?
    public var bibtex: String?
    public var pdfURL: String?
    public var arxivId: String?
    public var lang: String?
    public var blocks: [Block]

    public init(url: String, title: String, subtitle: String? = nil, authors: [String] = [], date: String? = nil,
                siteName: String? = nil, description: String? = nil, bibtex: String? = nil, blocks: [Block]) {
        self.url = url
        self.title = title
        self.subtitle = subtitle
        self.authors = authors
        self.date = date
        self.siteName = siteName
        self.description = description
        self.bibtex = bibtex
        self.blocks = blocks
    }

    enum CodingKeys: String, CodingKey { case url, title, subtitle, authors, date, siteName, description, bibtex, pdfURL, arxivId, lang, blocks }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        url = (try? c.decode(String.self, forKey: .url)) ?? ""
        title = (try? c.decode(String.self, forKey: .title)) ?? ""
        subtitle = (try? c.decode(String.self, forKey: .subtitle)).flatMap { $0.isEmpty ? nil : $0 }
        authors = (try? c.decode([String].self, forKey: .authors)) ?? []
        date = (try? c.decode(String.self, forKey: .date)).flatMap { $0.isEmpty ? nil : $0 }
        siteName = (try? c.decode(String.self, forKey: .siteName)).flatMap { $0.isEmpty ? nil : $0 }
        description = (try? c.decode(String.self, forKey: .description)).flatMap { $0.isEmpty ? nil : $0 }
        bibtex = (try? c.decode(String.self, forKey: .bibtex)).flatMap { $0.isEmpty ? nil : $0 }
        pdfURL = (try? c.decode(String.self, forKey: .pdfURL)).flatMap { $0.isEmpty ? nil : $0 }
        arxivId = (try? c.decode(String.self, forKey: .arxivId)).flatMap { $0.isEmpty ? nil : $0 }
        lang = try? c.decode(String.self, forKey: .lang)
        blocks = (try? c.decode([Block].self, forKey: .blocks)) ?? []
    }

    public static func load(_ url: URL) -> WebDocument? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(WebDocument.self, from: data)
    }

    public func save(to url: URL) throws {
        try FileManager.default.ensureDirectory(url.deletingLastPathComponent())
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .withoutEscapingSlashes]
        try enc.encode(self).write(to: url, options: .atomic)
    }

    public var publishedDate: Date? {
        guard let date else { return nil }
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = f.date(from: date) { return d }
        f.formatOptions = [.withInternetDateTime]
        if let d = f.date(from: date) { return d }
        f.formatOptions = [.withFullDate]
        return f.date(from: String(date.prefix(10)))
    }

    /// 正文字数（用于判断提取是否成功）
    public var textLength: Int {
        blocks.reduce(0) { $0 + ($1.text?.count ?? 0) + ($1.caption?.count ?? 0) }
    }

    // MARK: 翻译单元

    /// 需要翻译的一段文字。key：title / subtitle / t<块序号>（正文）/ c<块序号>（图注、表注）
    public struct Item: Sendable, Hashable {
        public var key: String
        public var text: String
        public var isCaption: Bool
        public var isTitle: Bool
    }

    /// 至少包含一个字母（纯数字、符号不翻译）
    static func worthTranslating(_ s: String) -> Bool {
        s.unicodeScalars.contains { $0.properties.isAlphabetic } && s.count >= 2
    }

    public var translatableItems: [Item] {
        var items: [Item] = []
        if Self.worthTranslating(title) { items.append(Item(key: "title", text: title, isCaption: false, isTitle: true)) }
        if let s = subtitle, Self.worthTranslating(s) { items.append(Item(key: "subtitle", text: s, isCaption: false, isTitle: false)) }
        for (i, b) in blocks.enumerated() where !b.isReference {
            switch b.k {
            case "h", "p", "li", "quote":
                if let t = b.text, Self.worthTranslating(t) { items.append(Item(key: "t\(i)", text: t, isCaption: false, isTitle: false)) }
            case "fig", "table":
                if let c = b.caption, Self.worthTranslating(c) { items.append(Item(key: "c\(i)", text: c, isCaption: true, isTitle: false)) }
            default:
                break
            }
        }
        return items
    }

    /// 供 AI 总结 / 对话使用的全文
    public var fullText: String {
        var parts: [String] = [title]
        if let s = subtitle { parts.append(s) }
        if !authors.isEmpty { parts.append(authors.joined(separator: ", ")) }
        for b in blocks {
            switch b.k {
            case "h": parts.append("\n" + String(repeating: "#", count: max(2, min(4, b.level ?? 2))) + " " + (b.text ?? ""))
            case "li": parts.append("- " + (b.text ?? ""))
            case "fig":
                if let c = b.caption, !c.isEmpty { parts.append("[图] " + c) }
            case "table":
                parts.append((b.caption.map { "[表] " + $0 + "\n" } ?? "") + (b.text ?? ""))
            default:
                if let t = b.text, !t.isEmpty { parts.append(t) }
            }
        }
        return parts.joined(separator: "\n\n")
    }

    /// 摘要：页面描述，否则用开头几段
    public var abstract: String {
        if let d = description, d.count >= 60 { return d }
        var s = ""
        for b in blocks where b.k == "p" || b.k == "quote" {
            guard let t = b.text else { continue }
            s += (s.isEmpty ? "" : " ") + t
            if s.count > 600 { break }
        }
        return String(s.prefix(1500))
    }

    /// 页面自带的 BibTeX，没有时生成一个 @misc
    public var citation: String {
        if let b = bibtex { return b }
        let year = publishedDate.map { String(Calendar(identifier: .gregorian).component(.year, from: $0)) } ?? ""
        let key = (authors.first?.split(separator: " ").last.map(String.init) ?? siteName ?? "web")
            .lowercased().filter { $0.isLetter || $0.isNumber } + year
        var lines = ["@misc{\(key),", "  title = {{\(title)}},"]
        if !authors.isEmpty { lines.append("  author = {\(authors.joined(separator: " and "))},") }
        if !year.isEmpty { lines.append("  year = {\(year)},") }
        if let s = siteName { lines.append("  howpublished = {\(s)},") }
        lines.append("  url = {\(url)}")
        lines.append("}")
        return lines.joined(separator: "\n")
    }
}

public enum WebURL {
    /// 去掉跟踪参数（utm_* 等）和锚点，用于去重与保存
    public static func normalize(_ s: String) -> URL? {
        var t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        if !t.contains("://"), t.contains("."), !t.contains(" ") { t = "https://" + t }
        guard var c = URLComponents(string: t), let scheme = c.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = c.host, host.contains(".") else { return nil }
        c.fragment = nil
        let tracking: Set<String> = ["fbclid", "gclid", "ref", "ref_src", "spm", "from", "share", "mc_cid", "mc_eid"]
        if let items = c.queryItems {
            let kept = items.filter { !$0.name.lowercased().hasPrefix("utm_") && !tracking.contains($0.name.lowercased()) }
            c.queryItems = kept.isEmpty ? nil : kept
        }
        return c.url
    }

    /// 文献库中的论文 ID
    public static func paperId(for url: URL) -> String {
        "web-" + StableHash.hex(url.absoluteString, bytes: 6)
    }
}
