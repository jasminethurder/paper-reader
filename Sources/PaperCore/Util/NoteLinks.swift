import Foundation

// MARK: - 笔记中的页码链接

public enum NoteLinks {
    /// 摘录后面的出处，例如“第 3 页”“第 3 页（中文 PDF）”
    public static func pageLabel(page: Int, doc: String) -> String {
        doc == "translated" ? "第 \(page) 页（中文 PDF）" : "第 \(page) 页"
    }

    /// 把笔记中的“第 N 页”变成可点击的链接（只在预览时转换，笔记文件本身不变）
    public static func linkify(_ markdown: String) -> String {
        guard let re = try? NSRegularExpression(pattern: #"第\s?(\d{1,4})\s?页(（中文 ?PDF）)?"#) else { return markdown }
        var out = ""
        var inFence = false
        for (k, line) in markdown.components(separatedBy: "\n").enumerated() {
            if k > 0 { out += "\n" }
            if line.trimmingCharacters(in: .whitespaces).hasPrefix("```") { inFence.toggle(); out += line; continue }
            if inFence { out += line; continue }
            let ns = line as NSString
            var cursor = 0
            var result = ""
            for m in re.matches(in: line, range: NSRange(location: 0, length: ns.length)) {
                result += ns.substring(with: NSRange(location: cursor, length: m.range.location - cursor))
                let page = ns.substring(with: m.range(at: 1))
                let doc = m.range(at: 2).location != NSNotFound ? "translated" : "original"
                result += "[\(ns.substring(with: m.range))](pr-page:\(doc):\(page))"
                cursor = m.range.location + m.range.length
            }
            result += ns.substring(from: cursor)
            out += result
        }
        return out
    }

    /// 解析 pr-page:<doc>:<页码>（页码从 1 开始）
    public static func parse(_ href: String) -> (doc: String, page: Int)? {
        let parts = href.split(separator: ":")
        guard parts.count == 3, parts[0] == "pr-page", let n = Int(parts[2]), n > 0 else { return nil }
        return (String(parts[1]), n)
    }
}
