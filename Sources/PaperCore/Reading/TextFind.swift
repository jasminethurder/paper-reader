import Foundation

/// 在 PDF 文字里查找。PDFKit 自带的查找不跨行：英文断词、中文在行尾断开时都会漏掉
public enum TextFind {
    /// 大小写、重音、全半角不敏感的折叠，不改变 UTF-16 长度（位置可以直接对应回原文）
    public static func fold(_ s: String) -> String {
        var out: [UInt16] = []
        out.reserveCapacity(s.utf16.count)
        for c in s {
            let u = c.utf16
            if u.count == 1, let a = u.first, a < 128 {
                out.append(a >= 65 && a <= 90 ? a + 32 : a)
                continue
            }
            // 汉字不用折叠
            if u.count == 1, let a = u.first, (0x4E00...0x9FFF).contains(a) { out.append(a); continue }
            let f = String(c).folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil).utf16
            out.append(contentsOf: f.count == u.count ? Array(f) : Array(u))
        }
        return String(decoding: out, as: UTF16.self)
    }

    static func isCJK(_ c: Character) -> Bool {
        c.unicodeScalars.first.map { (0x2E80...0x9FFF).contains($0.value) || (0xF900...0xFAFF).contains($0.value) || (0xFF00...0xFFEF).contains($0.value) } ?? false
    }

    /// 查询 → 正则：相邻字符之间可以有换行（前面可带连字符），空格对应任意空白，fi / fl 等连写也算
    static func pattern(_ query: String) -> String {
        let q = Array(fold(query).split(whereSeparator: \.isWhitespace).joined(separator: " "))
        guard !q.isEmpty else { return "" }
        let br = #"(?:[-­]?\s*\n\s*)?"#
        func literal(_ c: Character) -> String {
            switch c {
            case "-", "‐", "‑", "–": return #"[-‐‑–]"#
            case "'", "’", "‘": return "['’‘]"
            case "\"", "“", "”": return "[\"“”]"
            default: return NSRegularExpression.escapedPattern(for: String(c))
            }
        }
        func gap(_ a: Character, _ b: Character) -> String {
            if isCJK(a) || isCJK(b) { return #"\s*"# }
            if "-‐‑–".contains(a) { return #"\s*"# }
            return br
        }
        var out = ""
        var i = 0
        while i < q.count {
            let c = q[i]
            if c == " " {
                // 中英文之间的空格可有可无
                out += i > 0 && i + 1 < q.count && (isCJK(q[i - 1]) || isCJK(q[i + 1])) ? #"\s*"# : #"\s+"#
                i += 1
                continue
            }
            let rest = String(q[i..<min(q.count, i + 3)])
            var used = 1
            if rest.hasPrefix("ffi") || rest.hasPrefix("ffl") {
                let (tri, two, last) = rest.hasSuffix("i") ? ("ﬃ", "ﬁ", "i") : ("ﬄ", "ﬂ", "l")
                out += "(?:\(tri)|ﬀ\(br)\(last)|f\(br)\(two)|f\(br)f\(br)\(last))"
                used = 3
            } else if rest.hasPrefix("ff") { out += "(?:ﬀ|f\(br)f)"; used = 2 }
            else if rest.hasPrefix("fi") { out += "(?:ﬁ|f\(br)i)"; used = 2 }
            else if rest.hasPrefix("fl") { out += "(?:ﬂ|f\(br)l)"; used = 2 }
            else { out += literal(c) }
            i += used
            if i < q.count, q[i] != " " { out += gap(q[i - 1], q[i]) }
        }
        return out
    }

    public static func regex(_ query: String) -> NSRegularExpression? {
        let p = pattern(query)
        return p.isEmpty ? nil : try? NSRegularExpression(pattern: p)
    }

    /// folded 是 fold(_:) 处理过的文字；返回的范围可以直接用在原文上
    public static func ranges(_ regex: NSRegularExpression, in folded: String, limit: Int = 2000) -> [NSRange] {
        var out: [NSRange] = []
        regex.enumerateMatches(in: folded, range: NSRange(location: 0, length: (folded as NSString).length)) { m, _, stop in
            if let r = m?.range, r.length > 0 { out.append(r) }
            if out.count >= limit { stop.pointee = true }
        }
        return out
    }
}
