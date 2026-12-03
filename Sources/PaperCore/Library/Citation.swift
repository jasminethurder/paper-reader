import Foundation

/// 引用格式
public enum CitationStyle: String, CaseIterable, Identifiable, Sendable {
    case gbt7714, apa
    public var id: String { rawValue }
    public var label: String { self == .gbt7714 ? "GB/T 7714" : "APA" }
}

public enum AuthorNames {
    /// arXiv 的作者列表里，机构作者后面常跟一个单独的“:”
    public static func clean(_ names: [String]) -> [String] { names.filter { $0.contains(where: \.isLetter) } }

    /// 机构作者：Kimi Team、Grid Robotics、DeepSeek-AI……不能当成“名 + 姓”拆开。
    /// “AI”只认全大写，Bo Ai 是人名
    public static func isGroup(_ name: String) -> Bool {
        let words = name.split { $0 == " " || $0 == "," }.map { $0.trimmingCharacters(in: .punctuationCharacters) }.filter { !$0.isEmpty }
        guard words.count > 1, let last = words.last else { return false }
        if words[0] == "Team" || last == "AI" || last.hasSuffix("-AI") || name.contains(where: \.isNumber) { return true }
        if groupWords.contains(last.lowercased()) || words.contains(where: { companies.contains($0.lowercased()) }) { return true }
        // University of …、Institute for …
        return words.count > 2 && words.dropLast().contains { ["university", "institute", "department", "school", "academy"].contains($0.lowercased()) }
    }

    private static let groupWords: Set<String> = [
        "team", "teams", "group", "collaboration", "consortium", "lab", "labs", "laboratory", "laboratories", "research", "inc", "ltd", "corp",
        "corporation", "company", "foundation", "institute", "university", "initiative", "project", "committee", "community", "contributors", "authors",
        "association", "society", "center", "centre", "department", "academy", "robotics", "intelligence", "technologies", "technology", "organization",
    ]
    private static let companies: Set<String> = [
        "openai", "deepmind", "deepseek", "nvidia", "google", "microsoft", "bytedance", "alibaba", "tencent", "xiaomi", "huawei", "anthropic", "baidu",
    ]

    /// BibTeX 的 author 字段：机构名加花括号，免得被拆开
    public static func bibtex(_ names: [String]) -> String {
        clean(names).map { isGroup($0) ? "{\($0)}" : $0 }.joined(separator: " and ")
    }
}

public enum Citation {
    /// 姓名拆成 姓 + 名；中文名、机构名不拆
    static func split(_ name: String) -> (family: String, given: [String]) {
        let n = name.trimmingCharacters(in: .whitespaces)
        if AuthorNames.isGroup(n) || n.unicodeScalars.contains(where: { (0x4E00...0x9FFF).contains($0.value) }) { return (n, []) }
        if let c = n.firstIndex(of: ",") {
            return (String(n[..<c]).trimmingCharacters(in: .whitespaces), n[n.index(after: c)...].split(separator: " ").map(String.init))
        }
        var parts = n.split(separator: " ").map(String.init)
        guard parts.count > 1 else { return (n, []) }
        var family = [parts.removeLast()]
        if ["jr.", "jr", "sr.", "sr", "ii", "iii", "iv"].contains(family[0].lowercased()), parts.count > 1 { family.insert(parts.removeLast(), at: 0) }
        // 小写的姓氏前缀属于姓：van den Oord、de la Torre
        while parts.count > 1, let p = parts.last, let c = p.first, c.isLowercase { family.insert(parts.removeLast(), at: 0) }
        return (family.joined(separator: " "), parts)
    }

    /// Jean-Luc → J.-L.（dotted）或 J L；引号、括号里的昵称不算
    static func initials(_ given: [String], dotted: Bool) -> String {
        given.compactMap { g -> String? in
            if let c = g.first, "\"“”'‘(（".contains(c) { return nil }
            let hyphen = g.split(separator: "-").compactMap { $0.first(where: \.isLetter) }.map { String($0).uppercased() }
            guard !hyphen.isEmpty else { return nil }
            return dotted ? hyphen.map { $0 + "." }.joined(separator: "-") : hyphen.joined(separator: " ")
        }.joined(separator: " ")
    }

    /// 已知正式出处时按会议 / 期刊论文引用；preprint = true 时一律按 arXiv 预印本
    public static func format(_ p: Paper, style: CitationStyle, accessed: Date = Date(), preprint: Bool = false) -> String {
        let v = preprint ? nil : p.venue
        return style == .gbt7714 ? gbt(p, accessed: accessed, venue: v) : apa(p, venue: v)
    }

    /// 多篇一起复制：GB/T 7714 按给定顺序编号，APA 按作者排序
    public static func list(_ papers: [Paper], style: CitationStyle, accessed: Date = Date(), preprint: Bool = false) -> String {
        let items = papers.map { format($0, style: style, accessed: accessed, preprint: preprint) }
        guard items.count > 1 else { return items.first ?? "" }
        switch style {
        case .gbt7714: return items.enumerated().map { "[\($0.offset + 1)] \($0.element)" }.joined(separator: "\n")
        case .apa: return items.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }.joined(separator: "\n\n")
        }
    }

    static func day(_ d: Date, _ zone: TimeZone? = TimeZone(identifier: "UTC")) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = zone
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: d)
    }

    static func link(_ p: Paper) -> String? {
        if let a = p.arxivId { return "https://arxiv.org/abs/\(a)" }
        if let d = p.doi, !d.isEmpty { return "https://doi.org/\(d)" }
        return p.sourceURL
    }

    /// 论文集 / 期刊名。Findings 要写成 Findings of …
    static func container(_ v: Venue) -> String {
        guard v.isFindings else { return v.name }
        return "Findings of the Association for Computational Linguistics: \(v.short.replacingOccurrences(of: " Findings", with: ""))"
    }

    /// GB/T 7714—2015：最多列 3 位作者，姓全大写，机构名照原样
    static func gbt(_ p: Paper, accessed: Date, venue: Venue? = nil) -> String {
        let chinese = p.displayTitle.unicodeScalars.contains { (0x4E00...0x9FFF).contains($0.value) }
        let people = AuthorNames.clean(p.authors)
        var names = people.prefix(3).map { a -> String in
            let s = split(a)
            let i = initials(s.given, dotted: false)
            return i.isEmpty ? s.family : "\(s.family.uppercased()) \(i)"
        }.joined(separator: ", ")
        if people.count > 3 { names += chinese ? ", 等" : ", et al" }
        let head = (names.isEmpty ? "" : names + ". ") + p.displayTitle
        if let v = venue {
            let year = v.year ?? p.year
            let pages = v.pages.map { ": " + $0.replacingOccurrences(of: "–", with: "-") } ?? ""
            var s: String
            if v.kind == .journal {
                s = "\(head)[J]. \(container(v))" + (year.map { ", \($0)" } ?? "")
                if let vol = v.volume { s += ", \(vol)" + (v.issue.map { "(\($0))" } ?? "") }
            } else {
                s = "\(head)[C]//\(container(v))." + (year.map { " \($0)" } ?? "")
            }
            s += pages
            if !s.hasSuffix(".") { s += "." }
            return s + (v.doi.map { " DOI:\($0)." } ?? "")
        }
        guard let url = link(p) else {
            return head + "[Z]." + (p.year.map { " \($0)." } ?? "")
        }
        let date = p.published.map { "(\(day($0)))" } ?? ""
        return "\(head)[EB/OL]. \(date)[\(day(accessed, .current))]. \(url)."
    }

    /// 正式发表版本的 BibTeX；保留 arXiv 编号，两边都能查到
    public static func bibtex(_ p: Paper, venue v: Venue) -> String {
        let year = v.year ?? p.year
        let last = AuthorNames.clean(p.authors).first.map { split($0).family.lowercased().filter { $0.isLetter || $0.isNumber } } ?? "anon"
        let word = p.displayTitle.split { !$0.isLetter && !$0.isNumber }.map { $0.lowercased() }.first { !["a", "an", "the", "on", "in", "of"].contains($0) } ?? "paper"
        var f: [(String, String)] = [("title", "{\(p.title)}"), ("author", AuthorNames.bibtex(p.authors))]
        f.append((v.kind == .journal ? "journal" : "booktitle", container(v)))
        if let year { f.append(("year", String(year))) }
        if let x = v.volume { f.append(("volume", x)) }
        if let x = v.issue { f.append(("number", x)) }
        if let x = v.pages { f.append(("pages", x.replacingOccurrences(of: "–", with: "--"))) }
        if let x = v.doi { f.append(("doi", x)) } else if let x = v.url { f.append(("url", x)) }
        if let a = p.arxivId { f += [("eprint", a), ("archivePrefix", "arXiv")] }
        return "@\(v.kind == .journal ? "article" : "inproceedings"){\(last)\(year.map(String.init) ?? "")\(word),\n" + f.map { "  \($0.0) = {\($0.1)}" }.joined(separator: ",\n") + "\n}"
    }

    /// APA 第 7 版：超过 20 位作者时列前 19 位、省略号和最后一位
    static func apa(_ p: Paper, venue: Venue? = nil) -> String {
        func one(_ a: String) -> String {
            let s = split(a)
            let i = initials(s.given, dotted: true)
            return i.isEmpty ? s.family : "\(s.family), \(i)"
        }
        let names = AuthorNames.clean(p.authors).map(one)
        let who: String
        switch names.count {
        case 0: who = ""
        case 1: who = names[0]
        case 2...20: who = names.dropLast().joined(separator: ", ") + ", & " + names.last!
        default: who = names.prefix(19).joined(separator: ", ") + ", … " + names.last!
        }
        var s = who.isEmpty ? "" : who + (who.hasSuffix(".") ? " " : ". ")
        s += "(\((venue?.year ?? p.year).map(String.init) ?? "n.d.")). \(p.displayTitle)"
        if !".?!".contains(p.displayTitle.last ?? " ") { s += "." }
        if let v = venue {
            if v.kind == .journal {
                s += " \(container(v))"
                if let vol = v.volume { s += ", \(vol)" + (v.issue.map { "(\($0))" } ?? "") }
                if let pg = v.pages { s += ", \(pg)" }
                s += "."
            } else {
                s += " In \(container(v))" + (v.pages.map { " (pp. \($0))" } ?? "") + "."
            }
            if let d = v.doi { s += " https://doi.org/\(d)" } else if let u = v.url { s += " \(u)" }
            return s
        }
        if let a = p.arxivId { s += " arXiv. https://doi.org/10.48550/arXiv.\(a)" } else if let u = link(p) { s += " \(u)" }
        return s
    }
}
