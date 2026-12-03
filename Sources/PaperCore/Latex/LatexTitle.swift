import Foundation

/// 标题（LaTeX）→ 能放进列表、标签里的一行文字。
///
/// 作者常在标题里塞标志图、调位置和字号的命令、项目主页网址。`LatexPlain.toPlain` 会把这些命令的参数当成文字留下
/// （“-0.15emfig/star.pdfVLMs 是…”），这里按命令区分：参数不是文字的整个去掉，包着文字的只留文字。
public enum LatexTitle {
    /// 命令 → 有几个花括号参数不是文字；`keep` 表示最后还有一个参数是文字
    private static let commands: [String: (drop: Int, keep: Bool)] = {
        var m: [String: (Int, Bool)] = [:]
        for c in ["includegraphics", "includesvg", "vspace", "hspace", "vskip", "hskip", "label", "ref", "eqref", "cref", "Cref", "autoref", "footnote", "footnotetext", "footnotemark",
                  "thanks", "url", "urlstyle", "color", "pagecolor", "input", "phantom", "hphantom", "vphantom", "thispagestyle", "pagestyle", "stepcounter", "linespread", "fontfamily", "fontseries"] { m[c] = (1, false) }
        for c in ["fontsize", "rule", "setlength", "addtolength", "setcounter", "addtocounter"] { m[c] = (2, false) }
        m["definecolor"] = (3, false)
        for c in ["raisebox", "scalebox", "rotatebox", "textcolor", "colorbox", "href", "hyperref", "texorpdfstring", "parbox", "resizebox*"] { m[c] = (1, true) }
        for c in ["resizebox", "fcolorbox"] { m[c] = (2, true) }
        return m
    }()

    private static let symbols: [String: String] = [
        "alpha": "α", "beta": "β", "gamma": "γ", "delta": "δ", "epsilon": "ε", "varepsilon": "ε", "theta": "θ", "lambda": "λ", "mu": "μ", "pi": "π", "rho": "ρ",
        "sigma": "σ", "tau": "τ", "phi": "φ", "varphi": "φ", "chi": "χ", "psi": "ψ", "omega": "ω", "Gamma": "Γ", "Delta": "Δ", "Theta": "Θ", "Lambda": "Λ", "Pi": "Π",
        "Sigma": "Σ", "Phi": "Φ", "Psi": "Ψ", "Omega": "Ω", "times": "×", "cdot": "·", "rightarrow": "→", "to": "→", "leftrightarrow": "↔", "infty": "∞", "approx": "≈",
        "ss": "ß", "o": "ø", "O": "Ø", "l": "ł", "L": "Ł", "ae": "æ", "AE": "Æ", "oe": "œ", "aa": "å", "AA": "Å", "textendash": "–", "textemdash": "—", "ldots": "…", "dots": "…",
        "LaTeX": "LaTeX", "TeX": "TeX", "quad": " ", "qquad": " ", "newline": " ", "and": " ", "par": " ", "textsuperscript": "", "textasciitilde": "~", "texttildelow": "~", "textregistered": "®", "texttrademark": "™",
    ]
    private static let accents: [Character: Character] = ["'": "\u{301}", "`": "\u{300}", "^": "\u{302}", "\"": "\u{308}", "~": "\u{303}", "=": "\u{304}", ".": "\u{307}"]

    public static func plain(_ tex: String) -> String {
        var p = Parser(tex)
        var s = p.text(until: nil)
        s = s.replacingOccurrences(of: "``", with: "“").replacingOccurrences(of: "''", with: "”").replacingOccurrences(of: "---", with: "—").replacingOccurrences(of: "--", with: "–")
        return tighten(s)
    }

    /// 合并空白；两个汉字（或中文标点）之间的空格来自换行，去掉
    public static func tighten(_ s: String) -> String {
        s.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: #"(?<=[⺀-鿿！-｠“”])\s(?=[⺀-鿿！-｠“”])"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 译文标题。名字有时画在图里（WorldLeague 的标志），文字里就没有了，从原标题冒号前补上
    public static func translated(_ tex: String, original: String) -> String {
        let t = plain(tex)
        guard tex.contains("\\includegraphics") || tex.contains("\\includesvg"), !t.contains(where: { $0 == "：" || $0 == ":" }),
              let colon = original.firstIndex(of: ":") else { return t }
        let name = original[..<colon].trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty, name.count <= 30, name.split(separator: " ").count <= 3, t.range(of: name, options: .caseInsensitive) == nil else { return t }
        return name + "：" + t
    }

    /// 以前存下来的中文标题里有没有图片路径、尺寸、网址之类的残留
    public static func looksBroken(_ title: String) -> Bool {
        title.range(of: #"\.(pdf|png|jpe?g|eps|svg)|https?://|\d(em|ex|pt|cm|mm)(?![a-z])|^\s*-?\d*\.\d+\S*/"#, options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// 重新从分段文件取中文标题；没有分段文件或没译标题时返回 nil
    public static func rebuild(from segments: URL, original: String) -> String? {
        guard let data = try? Data(contentsOf: segments), let doc = try? JSONDecoder().decode(SegmentedDocument.self, from: data),
              let tex = doc.translatedTitleTex else { return nil }
        let t = translated(tex, original: original)
        return t.isEmpty ? nil : t
    }

    private struct Parser {
        let c: [Character]
        var i = 0
        init(_ s: String) { c = Array(s) }

        /// 读到 `stop`（不含）为止，返回可读的文字；花括号本身不留
        mutating func text(until stop: Character?) -> String {
            var out = ""
            while i < c.count {
                let ch = c[i]
                if ch == stop { return out }
                i += 1
                switch ch {
                case "{": out += text(until: "}"); if i < c.count { i += 1 }
                case "}", "$", "_": break
                case "^": break
                case "~": out += " "
                case "%": while i < c.count, c[i] != "\n" { i += 1 }
                case "\\": out += command()
                default: out.append(ch)
                }
            }
            return out
        }

        private mutating func command() -> String {
            guard i < c.count else { return "" }
            let ch = c[i]
            guard ch.isASCII, ch.isLetter else {
                i += 1
                switch ch {
                case "\\": option(); return " "
                case "%", "&", "#", "_", "$", "{", "}": return String(ch)
                case ",", ";", ":", " ", "\n", "/": return ch == "/" ? "" : " "
                case "!", "(", ")", "[", "]", "-": return ""
                default:
                    guard let mark = LatexTitle.accents[ch] else { return "" }
                    let base = c.indices.contains(i) && c[i] == "{" ? argument() : (c.indices.contains(i) ? next() : "")
                    let b = base == "ı" || base.isEmpty ? (base.isEmpty ? "" : "i") : base
                    return b.isEmpty ? "" : (String(b.first!) + String(mark) + b.dropFirst()).precomposedStringWithCanonicalMapping
                }
            }
            var name = ""
            while i < c.count, c[i].isASCII, c[i].isLetter { name.append(c[i]); i += 1 }
            if i < c.count, c[i] == "*" { i += 1 }
            if let spec = LatexTitle.commands[name] {
                options()
                for _ in 0..<spec.drop { skipArgument(); options() }
                return spec.keep ? argument() : ""
            }
            if name == "i" { return "ı" }
            if let s = LatexTitle.symbols[name] {
                // 命令名后面的空格不算文字：\pi 0 → π0
                if i < c.count, c[i] == " ", !s.isEmpty, s != " " { i += 1 }
                return s
            }
            // 换字体之类的命令：本身不留，后面花括号里的照常读
            options()
            while i < c.count, c[i] == " " { i += 1 }
            return ""
        }

        private mutating func next() -> String { defer { i += 1 }; return c[i] == "\\" ? { i += 1; return command() }() : String(c[i]) }

        private mutating func spaces() { while i < c.count, c[i].isWhitespace { i += 1 } }

        /// 花括号参数里的文字
        private mutating func argument() -> String {
            let start = i
            spaces()
            guard i < c.count, c[i] == "{" else { i = start; return "" }
            i += 1
            let t = text(until: "}")
            if i < c.count { i += 1 }
            return t
        }

        private mutating func skipArgument() {
            let start = i
            spaces()
            guard i < c.count, c[i] == "{" else { i = start; return }
            var depth = 0
            while i < c.count {
                if c[i] == "\\" { i += 2; continue }
                if c[i] == "{" { depth += 1 } else if c[i] == "}" { depth -= 1 }
                i += 1
                if depth == 0 { return }
            }
        }

        private mutating func option() {
            let start = i
            spaces()
            guard i < c.count, c[i] == "[" else { i = start; return }
            while i < c.count, c[i] != "]" { i += 1 }
            if i < c.count { i += 1 }
        }

        private mutating func options() {
            while true {
                let before = i
                option()
                if i == before { return }
            }
        }
    }
}
