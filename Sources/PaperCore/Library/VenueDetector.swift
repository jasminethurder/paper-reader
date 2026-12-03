import Foundation
import PDFKit

/// 从论文自己写明的内容里认出处：arXiv 备注、期刊引用、首页的会议声明。不联网。
/// 只认“已接收 / 已发表”，投稿中、挑战赛、模板之类的说法一律不算
public enum VenueDetector {
    /// 规则有实质变化时加一，已有的论文会重新识别一次
    public static let version = 1

    // MARK: 正则工具

    struct Match {
        let range: NSRange
        let groups: [String?]
    }

    static func regex(_ pattern: String, _ options: NSRegularExpression.Options = []) -> NSRegularExpression { try! NSRegularExpression(pattern: pattern, options: options) }

    static func matches(_ re: NSRegularExpression, _ s: String) -> [Match] {
        let ns = s as NSString
        return re.matches(in: s, range: NSRange(location: 0, length: ns.length)).map { m in
            Match(range: m.range, groups: (0..<m.numberOfRanges).map { m.range(at: $0).location == NSNotFound ? nil : ns.substring(with: m.range(at: $0)) })
        }
    }

    static func has(_ re: NSRegularExpression, _ s: String) -> Bool { re.firstMatch(in: s, range: NSRange(location: 0, length: (s as NSString).length)) != nil }

    static func squeeze(_ s: String) -> String {
        s.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: 备注

    /// 备注里常见、又不会和普通词混淆的简称（大小写照写）。后面标 ! 的必须带年份或“accepted”之类的词
    static let spelled: [(text: String, short: String, strict: Bool)] = {
        var out: [(String, String, Bool)] = []
        for item in VenueData.written.split(whereSeparator: { $0.isNewline || $0 == ";" }) {
            let f = item.split(separator: "=").map { $0.trimmingCharacters(in: .whitespaces) }
            guard let first = f.first, !first.isEmpty else { continue }
            let name = first.hasSuffix("!") ? String(first.dropLast()) : first
            for t in [first] + f.dropFirst().flatMap({ $0.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) } }) where !t.isEmpty {
                let strict = t.hasSuffix("!")
                out.append((strict ? String(t.dropLast()) : t, name, strict))
            }
        }
        return out.sorted { $0.0.count > $1.0.count }
    }()

    private static let mention: NSRegularExpression = {
        let names = spelled.map { NSRegularExpression.escapedPattern(for: $0.text).replacingOccurrences(of: #"\ "#, with: #"[ \-]"#).replacingOccurrences(of: " ", with: #"[ \-]"#) }.joined(separator: "|")
        return regex(#"(?<![A-Za-z0-9@/._])("# + names + #")(W?)(?![A-Za-z])"#)
    }()

    private static let accepted = regex(#"\b(accept(ed|ance)?|published|publication|appear(s|ed|ing)?|camera[- ]?ready|in press|proceedings|present(ed|ation)|selected|main conference|main track|final version|conference version|journal version)\b"#, .caseInsensitive)
    private static let refused = regex(#"\b(submi(t|ts|tted|ssion|tting)|under (double[- ]blind )?review|in review|reviewing|under consideration|extensions? (of|to)|extends|extended (from|abstract)|challenges?|competitions?|solutions?|winn(er|ing)s?|\d(st|nd|rd|th) place|place in|ranked|leaderboard|templates?|formats?|style|rebuttal|reject(ed|ion)?|withdr(aw|awn)|previous(ly)?|earlier|preliminary|predecessor|based on|builds? (up)?on|text overlap|substantial|tutorials?|prepared for|intended for|planned|targeting)\b"#, .caseInsensitive)
    private static let refusedAfter = regex(#"^\W{0,3}(under review|submission|in submission|submitted|(\S+ ){0,4}(challenges?|competitions?)|template|format|style|tutorial|rebuttal|reject|withdraw|reviewer|workshop proposal|version of (this|the) paper|demo video|talk)\b"#, .caseInsensitive)
    private static let workshop = regex(#"\bworkshops?\b"#, .caseInsensitive)
    private static let findings = regex(#"\bfindings\b"#, .caseInsensitive)
    private static let award = regex(#"\b(best (student )?(paper|systems? paper)( award)?( (finalist|candidate|nominee|runner[- ]?up|honou?rable mention))?|outstanding (student )?paper( award)?|honou?rable mention|distinguished paper( award)?|test of time( award)?|award (candidate|finalist)|oral|spotlight|highlight(ed)?|notable top[- ]?\d+ ?%|top[- ]?\d+(\.\d+)? ?%)(?![A-Za-z])"#, .caseInsensitive)
    private static let track = regex(#"\b(datasets? (and|&|and the) benchmarks?|d ?& ?b|position paper|demo(nstration)?s?( track| paper)?|short papers?|industry|industrial|creative ai|late[- ]breaking|doctoral consortium|journal track)\b"#, .caseInsensitive)

    /// arXiv 备注（comment）
    public static func comment(_ raw: String, published: Date? = nil) -> Venue? {
        let s = squeeze(raw.replacingOccurrences(of: "\\", with: " "))
        guard !s.isEmpty else { return nil }
        let ns = s as NSString
        // 分句：分号、句号（小数、缩写除外）
        let cuts = matches(regex(#"[;。；]|(?<=[a-z\d)\]]{2})\.(?=\s|$)|\n"#), s).map(\.range.location)
        func clause(_ at: Int) -> NSRange {
            let a = cuts.last { $0 < at }.map { $0 + 1 } ?? 0
            let b = cuts.first { $0 >= at } ?? ns.length
            return NSRange(location: a, length: max(0, b - a))
        }
        var best: (venue: Venue, score: Int)?
        func consider(_ entry: VenueTable.Entry, at range: NSRange, isW: Bool, strict: Bool) {
            let c = clause(range.location)
            let before = ns.substring(with: NSRange(location: c.location, length: max(0, range.location - c.location)))
            let end = range.location + range.length
            let after = ns.substring(with: NSRange(location: end, length: max(0, c.location + c.length - end)))
            let year = year(after: after, before: before)
            // 离这次提到最近的动词说了算：“submitted to ICML, accepted at NeurIPS”
            let near = nearest(before)
            if near == .refused || has(refusedAfter, strippingYear(after)) { return }
            let positive = near == .accepted || has(accepted, after)
            if strict && !positive && year == nil { return }
            // 只写了期刊名而没有“已接收”，多半只是提到
            if entry.kind == .journal && !positive && year == nil { return }
            if let y = year, let p = published {
                let base = Calendar(identifier: .gregorian).component(.year, from: p)
                if y < base - 1 || y > base + 4 { return }
            }
            var v = Venue(entry, year: year, source: .comment)
            let around = before.suffix(60) + " " + after
            if isW || has(workshop, after) || has(workshop, String(before.suffix(70))) && !before.contains(",") { v = asWorkshop(v) }
            else if has(findings, String(around)) { v.note = "Findings" }
            if v.note == nil { v.note = note(in: s, near: String(around)) }
            let score = (positive ? 4 : 0) + (year != nil ? 2 : 0) + (v.kind == .workshop ? -3 : 0)
            if best == nil || score > best!.score { best = (v, score) }
        }
        for m in matches(mention, s) {
            guard let t = m.groups[1], let hit = spelled.first(where: { sameSpelling($0.text, t) }), let e = VenueTable.entry(short: hit.short) else { continue }
            consider(e, at: m.range, isW: m.groups[2] == "W", strict: hit.strict)
        }
        if best == nil || best!.score < 4 {
            // 写的是全称：Accepted to IEEE Robotics and Automation Letters
            for c in sentences(s, cuts: cuts) where VenueTable.find(in: c.text) != nil {
                guard let e = VenueTable.find(in: c.text) else { continue }
                let key = VenueTable.normalize(e.name).split(separator: " ").first.map(String.init) ?? ""
                let at = (c.text as NSString).range(of: key, options: [.caseInsensitive, .diacriticInsensitive])
                guard at.location != NSNotFound else { continue }
                if best?.venue.short == e.short { continue }
                consider(e, at: NSRange(location: c.start + at.location, length: at.length), isW: false, strict: true)
            }
        }
        return best?.venue
    }

    private static func sentences(_ s: String, cuts: [Int]) -> [(text: String, start: Int)] {
        let ns = s as NSString
        var out: [(String, Int)] = [], a = 0
        for c in cuts + [ns.length] where c > a {
            out.append((ns.substring(with: NSRange(location: a, length: c - a)), a))
            a = c + 1
        }
        return out
    }

    private static func sameSpelling(_ a: String, _ b: String) -> Bool { a.replacingOccurrences(of: "-", with: " ") == b.replacingOccurrences(of: "-", with: " ") }

    private enum Verb { case accepted, refused }

    /// 前文里离得最近的判断词
    private static func nearest(_ before: String) -> Verb? {
        let a = matches(accepted, before).last?.range.location ?? -1
        let r = matches(refused, before).last?.range.location ?? -1
        if a < 0 && r < 0 { return nil }
        // “accepted for publication as an extension of …”：后出现的说了算
        return a > r ? .accepted : .refused
    }

    private static func strippingYear(_ s: String) -> String {
        s.replacingOccurrences(of: #"^[\s,'’()\-–]*(20)?\d{2}\)?"#, with: "", options: .regularExpression)
    }

    /// 紧跟在后面（或紧挨在前面）的年份：CVPR 2024、CVPR'24、CVPR24、2024 CVPR
    private static func year(after: String, before: String) -> Int? {
        if let m = matches(regex(#"^[\s,:(\-–]{0,3}(20[0-4]\d)(?!\d)"#), after).first, let y = m.groups[1] { return Int(y) }
        if let m = matches(regex(#"^\s?[-–]?\s?['’`‘]?(\d{2})(?![\d%./:])"#), after).first, let y = m.groups[1].flatMap({ Int($0) }), (10...45).contains(y) { return 2000 + y }
        // 中间隔着几个词：ICML Workshop on X 2024、NeurIPS Datasets and Benchmarks Track (2023)
        if let m = matches(regex(#"^[^;.]{0,90}?\b(20[0-4]\d)(?!\d)"#), after).first, let y = m.groups[1] { return Int(y) }
        if let m = matches(regex(#"\b(20[0-4]\d)\s+(IEEE|ACM|IEEE/RSJ|IEEE/CVF)?\s?$"#), before).first, let y = m.groups[1] { return Int(y) }
        return nil
    }

    static func asWorkshop(_ v: Venue) -> Venue {
        var w = v
        w.kind = .workshop
        if !w.short.hasSuffix("Workshop") { w.short += " Workshop" }
        if !w.name.hasSuffix("Workshops") { w.name += " Workshops" }
        return w
    }

    /// Oral、Best Paper 等
    static func note(in whole: String, near: String) -> String? {
        for s in [near, whole] {
            let found = matches(award, s).map { $0.groups[0]!.lowercased().replacingOccurrences(of: "-", with: " ") }
            if let b = found.first(where: { $0.contains("best") || $0.contains("outstanding") || $0.contains("distinguished") || $0.contains("test of time") || $0.contains("award") || $0.contains("mention") }) {
                return b.split(separator: " ").map { $0 == "of" ? "of" : $0.prefix(1).uppercased() + $0.dropFirst() }.joined(separator: " ").replacingOccurrences(of: " Award", with: "")
            }
            if found.contains("oral") { return "Oral" }
            if found.contains("spotlight") { return "Spotlight" }
            if found.contains(where: { $0.hasPrefix("highlight") }) { return "Highlight" }
            if let t = found.first(where: { $0.contains("top") }) { return t.replacingOccurrences(of: "notable ", with: "").replacingOccurrences(of: "top", with: "Top").replacingOccurrences(of: " %", with: "%") }
        }
        guard let t = matches(track, near).first?.groups[0]?.lowercased() else { return nil }
        if t.contains("dataset") || t.contains("d&b") || t.contains("d & b") { return "Datasets & Benchmarks" }
        if t.hasPrefix("demo") { return "Demo" }
        if t.hasPrefix("short") { return "Short Paper" }
        if t.hasPrefix("position") { return "Position Paper" }
        if t.hasPrefix("industr") { return "Industry Track" }
        return nil
    }

    // MARK: 期刊引用

    /// arXiv 的 journal_ref：写在这里就是已经发表
    public static func journalRef(_ raw: String, doi: String? = nil) -> Venue? {
        let s = squeeze(raw)
        guard s.count >= 3 else { return nil }
        // 卷期页等数字里的年份：取最后一个像年份的
        let year = matches(regex(#"(?<!\d)((?:19[6-9]|20[0-4])\d)(?!\d)"#), s).last?.groups[1].flatMap { Int($0) }
        let pages = matches(regex(#"(?:pp?\.?|pages?)\s*(\d+\s*[-–—]+\s*\d+)"#, .caseInsensitive), s).first?.groups[1].map { $0.replacingOccurrences(of: #"\s*[-–—]+\s*"#, with: "–", options: .regularExpression) }
        let volume = matches(regex(#"\bvol(?:ume|\.)?\s*(\d+)"#, .caseInsensitive), s).first?.groups[1]
        let issue = matches(regex(#"\b(?:no\.?|issue|number)\s*(\d+)"#, .caseInsensitive), s).first?.groups[1]
        var v: Venue
        let mentioned = matches(mention, s).first.flatMap { m in spelled.first { sameSpelling($0.text, m.groups[1] ?? "") }.flatMap { VenueTable.entry(short: $0.short) } }
        if let e = VenueTable.match(container: s) ?? mentioned ?? leading(s) {
            v = Venue(e, year: year, source: .journalRef)
            if has(workshop, s), e.kind == .conference { v = asWorkshop(v) } else if has(findings, s) { v.note = "Findings" }
        } else {
            // 对照表里没有：取第一个数字或逗号之前的部分当名称
            let name = s.replacingOccurrences(of: #"^\s*(in:?|proc(eedings|\.)? of( the)?)\s+"#, with: "", options: [.regularExpression, .caseInsensitive])
                .replacingOccurrences(of: #"\s*[,(]?\s*(vol(ume|\.)?\b|no\.|pp?\.|\d).*$"#, with: "", options: [.regularExpression, .caseInsensitive])
                .trimmingCharacters(in: CharacterSet(charactersIn: " ,.;:(）)"))
            guard name.count >= 3, name.count <= 160, name.contains(where: \.isLetter) else { return nil }
            let conf = has(regex(#"\b(conference|symposium|workshop|meeting|congress|proc(eedings)?)\b"#, .caseInsensitive), s)
            v = Venue(short: name, name: name, year: year, kind: conf ? (has(workshop, s) ? .workshop : .conference) : .journal, source: .journalRef)
        }
        v.pages = pages
        if v.kind == .journal {
            v.volume = volume
            v.issue = issue
        }
        v.doi = doi
        return v
    }

    /// 开头就是期刊名：“Neurocomputing 512 (2022) 1-12”
    private static func leading(_ s: String) -> VenueTable.Entry? {
        let head = s.replacingOccurrences(of: #"\s*[,(]?\s*(vol(ume|\.)?\b|no\.|pp?\.|\d).*$"#, with: "", options: [.regularExpression, .caseInsensitive])
        return head.count >= 3 && head.count < s.count ? VenueTable.match(container: head) : nil
    }

    // MARK: 首页

    /// 声明前面紧挨着“Submitted to”“Under review”：还在投稿
    private static let pending = regex(#"(under (double[- ]blind )?review|submi\w+)[^.]{0,30}$"#, .caseInsensitive)

    /// 首页文字（去掉换行）里的会议声明
    public static func firstPage(_ raw: String) -> Venue? {
        let s = squeeze(raw.replacingOccurrences(of: "-\n", with: "-"))
        guard !s.isEmpty else { return nil }
        func entry(_ short: String) -> VenueTable.Entry? { VenueTable.entry(short: short) }
        func stated(_ m: Match) -> Bool {
            let a = max(0, m.range.location - 50)
            return !has(pending, (s as NSString).substring(with: NSRange(location: a, length: m.range.location - a)))
        }
        func make(_ e: VenueTable.Entry?, _ year: String?, note: String? = nil) -> Venue? {
            guard let e else { return nil }
            return Venue(e, year: year.flatMap { Int($0) }, note: note, source: .firstPage)
        }
        // Published as a conference paper at ICLR 2021 / COLM 2024
        if let m = matches(regex(#"Published as (?:a|an) (conference|workshop|blog\w*|tiny|short)? ?(?:paper|post)? ?(?:at|in) ([A-Z][A-Za-z\-]{2,10}) ?(20\d\d)"#, .caseInsensitive), s).first, let e = entry(m.groups[2] ?? "") {
            let v = make(e, m.groups[3])
            return m.groups[1]?.lowercased() == "workshop" ? v.map(asWorkshop) : v
        }
        // 38th Conference on Neural Information Processing Systems (NeurIPS 2024) [Track on Datasets and Benchmarks]
        if let m = matches(regex(#"\b\d+ ?(?:st|nd|rd|th) (?:Annual )?Conference on (Neural Information Processing Systems|Robot Learning)(?: ?\((NeurIPS|NIPS|CoRL) (20\d\d)\))?([^.]{0,70})"#, .caseInsensitive), s).first(where: stated) {
            let e = entry(m.groups[1]!.lowercased().hasPrefix("neural") ? "NeurIPS" : "CoRL")
            let tail = m.groups[4] ?? ""
            let v = make(e, m.groups[3], note: has(regex("datasets? and benchmarks?", .caseInsensitive), tail) ? "Datasets & Benchmarks" : nil)
            return has(workshop, tail) ? v.map(asWorkshop) : v
        }
        // Proceedings of the 41st International Conference on Machine Learning, Vienna, Austria. PMLR 235, 2024.
        if let m = matches(regex(#"Proceedings of the (?:\d+ ?(?:st|nd|rd|th) )?(International Conference on Machine Learning|Conference on Robot Learning|International Conference on Artificial Intelligence and Statistics|Conference on Uncertainty in Artificial Intelligence)[^.]{0,80}\.? ?PMLR (?:volume )?\d+:?[^.]{0,20}?,? (20\d\d)"#, .caseInsensitive), s).first {
            return make(VenueTable.find(in: m.groups[1]!), m.groups[2])
        }
        // Published in Transactions on Machine Learning Research (08/2024)
        if let m = matches(regex(#"Published in Transactions on Machine Learning Research ?\(\d{1,2}/(20\d\d)\)"#, .caseInsensitive), s).first { return make(entry("TMLR"), m.groups[1]) }
        // IEEE ROBOTICS AND AUTOMATION LETTERS. PREPRINT VERSION. ACCEPTED JUNE, 2023
        if let m = matches(regex(#"IEEE ROBOTICS AND AUTOMATION LETTERS\.? ?PREPRINT VERSION\.? ?ACCEPTED (?:[A-Z]+,? ?)?(20\d\d)"#, .caseInsensitive), s).first { return make(entry("RA-L"), m.groups[1]) }
        // This article has been accepted for publication in IEEE Transactions on …
        if let m = matches(regex(#"has been accepted for (?:publication|inclusion|presentation) (?:in|at) (?:a future issue of )?([^.]{8,140})\."#, .caseInsensitive), s).first, let e = VenueTable.find(in: m.groups[1]!) {
            return make(e, matches(regex(#"(20\d\d)"#), m.groups[1]!).first?.groups[1])
        }
        // ACM：SIGGRAPH '23 Conference Proceedings, August 06–10, 2023；ACM Trans. Graph., Vol. 42, No. 4 … 2023
        if let m = matches(regex(#"ACM Trans\. Graph\.,? Vol\. (\d+), No\. (\d+)[^.]{0,80}\. (?:Article [\d:]+\. )?Publication date: [A-Z][a-z]+ (20\d\d)"#), s).first {
            var v = make(entry("TOG"), m.groups[3])
            v?.volume = m.groups[1]
            v?.issue = m.groups[2]
            return v
        }
        if let m = matches(regex(#"\b(SIGGRAPH Asia|SIGGRAPH|MM|KDD|CHI|WWW|SIGIR|CIKM|RecSys|UIST|HRI|WSDM|MobiCom|CCS) ['’](\d\d)(?: Conference (?:Papers|Proceedings))?, [A-Z][a-z]+ \d"#), s).first, let e = entry(m.groups[1]!) {
            return make(e, "20" + m.groups[2]!)
        }
        // The … IEEE Open Access version
        if let m = matches(regex(#"This (CVPR|ICCV|WACV|ECCV) (workshop )?paper is the Open Access version"#, .caseInsensitive), s).first {
            let v = make(entry(m.groups[1]!), nil)
            return m.groups[2] == nil ? v : v.map(asWorkshop)
        }
        // ACL Anthology：Proceedings of the 62nd Annual Meeting … (Volume 1: Long Papers), pages 1–20 August 11-16, 2024
        if let m = matches(regex(#"(Proceedings of the [^.]{10,170}|Findings of the Association for Computational Linguistics: ?[A-Z\-]{3,12} (?:20\d\d)),? (?:\(Volume[^)]*\),? )?pages? \d+ ?[–-]+ ?\d+[^.]{0,60}?(20\d\d)"#), s).first, let name = m.groups[1] {
            if let f = matches(regex(#"^Findings of the Association for Computational Linguistics: ?([A-Z\-]{3,12}) (20\d\d)"#), name).first, let e = entry(f.groups[1]!) {
                return make(e, f.groups[2], note: "Findings")
            }
            if let e = VenueTable.find(in: name) {
                let v = make(e, m.groups[2], note: has(regex("short papers", .caseInsensitive), name) ? "Short Paper" : nil)
                return has(workshop, name) ? v.map(asWorkshop) : v
            }
        }
        return nil
    }

    /// arXiv 页面上写明的出处（还没下载的论文用）
    public static func stated(_ m: ArxivMetadata) -> Venue? { local(comment: m.comment, journalRef: m.journalRef, doi: m.doi, published: m.published, firstPage: nil).first }

    /// 论文首页的文字；PDF 还没有下载好时是 nil
    public static func firstPageText(of pdf: URL) -> String? {
        guard let doc = PDFDocument(url: pdf), let page = doc.page(at: 0) else { return nil }
        return String((page.string ?? "").prefix(9000))
    }

    /// 本地能确定的出处
    public static func local(comment c: String?, journalRef j: String?, doi: String?, published: Date?, firstPage text: String?) -> [Venue] {
        var out: [Venue] = []
        func add(_ v: Venue?) {
            guard let v else { return }
            if let i = out.firstIndex(where: { $0.isSameVenue(v) }) { out[i] = out[i].filled(from: v) } else { out.append(v) }
        }
        add(text.flatMap(firstPage))
        add(c.flatMap { comment($0, published: published) })
        add(j.flatMap { journalRef($0, doi: doi) })
        return out
    }
}
