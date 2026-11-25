import Foundation

/// arXiv 论文编号，例如 2610.39302v1 或 hep-th/9901001
public struct ArxivID: Hashable, Codable, Sendable, CustomStringConvertible {
    public var base: String
    public var version: Int?

    public init(base: String, version: Int? = nil) {
        self.base = base
        self.version = version
    }

    public var versioned: String { version.map { "\(base)v\($0)" } ?? base }
    /// 可用作文件夹名的编号（旧式编号中的 / 替换为 _）
    public var fileSafe: String { base.replacingOccurrences(of: "/", with: "_") }
    public var description: String { versioned }

    public var absURL: URL { URL(string: "https://arxiv.org/abs/\(versioned)")! }

    private static let newStyle = try! NSRegularExpression(pattern: #"(?<![\d.])(\d{4}\.\d{4,5})(?:v(\d+))?(?![\d])"#)
    private static let oldStyle = try! NSRegularExpression(pattern: #"([a-z][a-z\-]+(?:\.[A-Z]{2})?/\d{7})(?:v(\d+))?"#)

    /// 解析各种形式的输入：arXiv 链接（abs/pdf/html/e-print）、alphaxiv / huggingface papers 链接、arXiv:xxxx、纯编号
    public static func parse(_ raw: String) -> ArxivID? {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.isEmpty { return nil }
        s = s.replacingOccurrences(of: "arXiv:", with: "", options: .caseInsensitive)
        // 去掉 .pdf 后缀
        if s.lowercased().hasSuffix(".pdf") { s = String(s.dropLast(4)) }
        let ns = s as NSString
        let range = NSRange(location: 0, length: ns.length)
        if let m = newStyle.firstMatch(in: s, range: range) {
            let base = ns.substring(with: m.range(at: 1))
            var v: Int? = nil
            if m.range(at: 2).location != NSNotFound { v = Int(ns.substring(with: m.range(at: 2))) }
            // 年月校验：前两位年份，后两位月份 01-12
            let mm = Int(base.dropFirst(2).prefix(2)) ?? 0
            if (1...12).contains(mm) { return ArxivID(base: base, version: v) }
        }
        if let m = oldStyle.firstMatch(in: s, range: range) {
            let base = ns.substring(with: m.range(at: 1))
            var v: Int? = nil
            if m.range(at: 2).location != NSNotFound { v = Int(ns.substring(with: m.range(at: 2))) }
            return ArxivID(base: base, version: v)
        }
        return nil
    }

    /// 字符串中是否看起来包含 arXiv 链接（用于剪贴板检测）
    public static func looksLikeArxiv(_ s: String) -> Bool {
        let lower = s.lowercased()
        guard lower.count < 400 else { return false }
        if lower.contains("arxiv.org") || lower.contains("alphaxiv.org") || lower.contains("huggingface.co/papers") || lower.hasPrefix("arxiv:") {
            return parse(s) != nil
        }
        // 纯编号
        let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.range(of: #"^\d{4}\.\d{4,5}(v\d+)?$"#, options: .regularExpression) != nil { return parse(trimmed) != nil }
        return false
    }
}
