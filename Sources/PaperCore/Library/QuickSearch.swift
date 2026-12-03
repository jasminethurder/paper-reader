import Foundation

/// ⌘K 快速查找的匹配打分
public enum QuickMatch {
    /// 大小写、重音、全角半角、上下标数字都不区分（π₀ = π0）
    public static func fold(_ s: String) -> String {
        s.precomposedStringWithCompatibilityMapping.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
    }

    private static let greekNames: [Character: String] = [
        "α": "alpha", "β": "beta", "γ": "gamma", "δ": "delta", "ε": "epsilon", "ϵ": "epsilon", "ζ": "zeta", "η": "eta", "θ": "theta", "κ": "kappa",
        "λ": "lambda", "μ": "mu", "ν": "nu", "ξ": "xi", "π": "pi", "ρ": "rho", "σ": "sigma", "τ": "tau", "φ": "phi", "ϕ": "phi", "χ": "chi", "ψ": "psi", "ω": "omega",
    ]

    /// 标题里的希腊字母换成拉丁拼写，让 “pi0” 也能找到 “π₀”。没有希腊字母时返回 nil。参数是 fold 过的文字
    public static func latinizedGreek(_ folded: String) -> String? {
        guard folded.contains(where: { greekNames[$0] != nil }) else { return nil }
        return folded.map { greekNames[$0] ?? String($0) }.joined()
    }

    /// 查询里的每个词都要命中某个字段；命中越靠前、字段越重要，分越高。有词没命中时返回 nil
    public static func score(_ query: String, in fields: [(text: String, weight: Double)]) -> Double? {
        let tokens = fold(query).split(whereSeparator: \.isWhitespace).map(String.init)
        guard !tokens.isEmpty else { return 0 }
        let folded = fields.filter { !$0.text.isEmpty }.flatMap { f -> [(String, Double)] in
            let t = fold(f.text)
            return [(t, f.weight)] + (latinizedGreek(t).map { [($0, f.weight)] } ?? [])
        }
        var total = 0.0
        for t in tokens {
            var best = 0.0
            for (f, w) in folded { best = max(best, quality(t, f) * w) }
            guard best > 0 else { return nil }
            total += best
        }
        return total / Double(tokens.count)
    }

    /// 汉字转拼音：全拼（不带空格）和首字母，让 “fy”“fanyi” 也能找到 “翻译”。没有汉字时返回 nil
    public static func pinyin(_ s: String) -> (full: String, initials: String)? {
        guard s.unicodeScalars.contains(where: { (0x4E00...0x9FFF).contains($0.value) }) else { return nil }
        var full = "", initials = ""
        for ch in s {
            if let u = ch.unicodeScalars.first, (0x4E00...0x9FFF).contains(u.value),
               let latin = String(ch).applyingTransform(.mandarinToLatin, reverse: false)?.folding(options: .diacriticInsensitive, locale: nil), let c = latin.first {
                full += latin
                initials.append(c)
            } else if ch.isLetter || ch.isNumber {
                full.append(ch)
                initials.append(ch)
            }
        }
        return (full.lowercased(), initials.lowercased())
    }

    static func quality(_ t: String, _ f: String) -> Double {
        if f == t { return 1 }
        if f.hasPrefix(t) { return 0.9 }
        if let r = f.range(of: t) {
            let before = f[f.index(before: r.lowerBound)]
            return before.isLetter || before.isNumber ? 0.55 : 0.75
        }
        // 首字母缩写：dp → Diffusion Policy
        if t.count >= 2, t.count <= 8, t.allSatisfy(\.isLetter) {
            let initials = String(f.split { !$0.isLetter && !$0.isNumber }.compactMap(\.first))
            if initials.contains(t) { return 0.5 }
        }
        return 0
    }
}

/// 在文本文件里直接查找一个短语（全文、译文、笔记），不建索引。
/// 按字节比较，英文不分大小写；短语里的空格可以匹配任意长度的空白（跨行也能找到）
public enum FastTextSearch {
    public struct Hit: Sendable, Hashable {
        public var snippet: String
        /// 命中处在文件里的位置比例（0...1）
        public var position: Double
    }

    public static func find(_ phrase: String, in url: URL, limit: Int = 2, context: Int = 70) -> [Hit] {
        let words = phrase.lowercased().split(whereSeparator: \.isWhitespace).map { Array($0.utf8) }
        guard !words.isEmpty, words.reduce(0, { $0 + $1.count }) >= 2, let data = try? Data(contentsOf: url, options: .mappedIfSafe), !data.isEmpty else { return [] }
        return data.withUnsafeBytes { raw -> [Hit] in
            let b = raw.bindMemory(to: UInt8.self)
            let n = b.count
            @inline(__always) func lower(_ c: UInt8) -> UInt8 { c >= 65 && c <= 90 ? c + 32 : c }
            @inline(__always) func space(_ c: UInt8) -> Bool { c == 32 || c == 10 || c == 13 || c == 9 || c == 126 }
            func match(at start: Int) -> Int? {
                var i = start
                for (k, w) in words.enumerated() {
                    if k > 0 {
                        let s = i
                        while i < n, space(b[i]) { i += 1 }
                        if i == s { return nil }
                    }
                    guard i + w.count <= n else { return nil }
                    for c in w { if lower(b[i]) != c { return nil }; i += 1 }
                }
                return i
            }
            var hits: [Hit] = []
            let head = words[0][0]
            var i = 0
            while i < n, hits.count < limit {
                if lower(b[i]) == head, let end = match(at: i) {
                    let a = max(0, i - context), z = min(n, end + context)
                    let s = trimPartialWords(String(decoding: UnsafeRawBufferPointer(rebasing: raw[a..<z]), as: UTF8.self), start: a > 0, end: z < n)
                    hits.append(Hit(snippet: clean(s), position: Double(i) / Double(n)))
                    i = end + context
                } else {
                    i += 1
                }
            }
            return hits
        }
    }

    /// 片段两头被截断的英文单词去掉（中文按字截断，不用管）
    static func trimPartialWords(_ s: String, start: Bool, end: Bool) -> String {
        var t = Substring(s.replacingOccurrences(of: "\u{FFFD}", with: ""))
        func word(_ c: Character) -> Bool { c.isASCII && (c.isLetter || c.isNumber || c == "\\" || c == "{") }
        if start, let c = t.first, word(c), let i = t.prefix(30).firstIndex(where: \.isWhitespace) { t = t[i...] }
        if end, let c = t.last, word(c), let i = t.suffix(30).lastIndex(where: \.isWhitespace) { t = t[..<i] }
        return String(t)
    }

    /// 去掉 LaTeX 命令和占位符，只留可读的文字
    static func clean(_ s: String) -> String {
        s.replacingOccurrences(of: #"\\(label|[A-Za-z]*cite[A-Za-z]*|[A-Za-z]*ref|input|includegraphics|vspace|hspace)\*?\s*(\[[^\]]*\])*\s*\{[^{}]*\}"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: #"\[\[M\d+\]\]|\\\\"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: #"\\(begin|end)\{[^{}]*\}"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: #"\\[A-Za-z]+\*?"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: "~", with: " ")
            .replacingOccurrences(of: #"[{}$\\]+"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: #" ([,.;:)，。；：、）])"#, with: "$1", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
    }
}
