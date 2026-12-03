import Foundation
import PDFKit

/// 参考文献列表里的一条
public struct PDFReferenceEntry: Sendable, Hashable {
    public var text: String
    public var title: String?
    public var arxivId: String?
    public var doi: String?
    public var year: Int?

    /// 是不是文献库里这一篇：arXiv 编号相同，或条目里完整包含它的标题
    public func matches(_ p: Paper) -> Bool {
        if let arxivId, let pid = p.arxivId, arxivId == pid { return true }
        let t = PDFAligner.normalize(p.displayTitle)
        return t.count >= 16 && PDFAligner.normalize(text).contains(t)
    }
}

/// 从 PDF 的引用链接找到被引的那条参考文献
public enum PDFReferences {
    // MARK: 链接名称

    /// 链接目标的名称（hyperref 生成的 cite.xxx、figure.1、equation.2 等）。
    /// PDFKit 不提供这个信息，直接读 PDF 里的原始字典
    public static func destinationName(_ ann: PDFAnnotation) -> String? {
        guard let page = ann.page, let dict = page.pageRef?.dictionary else { return nil }
        var annots: CGPDFArrayRef?
        guard CGPDFDictionaryGetArray(dict, "Annots", &annots), let annots else { return nil }
        let b = ann.bounds
        for i in 0..<CGPDFArrayGetCount(annots) {
            var d: CGPDFDictionaryRef?
            var r: CGPDFArrayRef?
            guard CGPDFArrayGetDictionary(annots, i, &d), let d, CGPDFDictionaryGetArray(d, "Rect", &r), let r else { continue }
            var v = [CGPDFReal](repeating: 0, count: 4)
            guard (0..<4).allSatisfy({ CGPDFArrayGetNumber(r, $0, &v[$0]) }) else { continue }
            let rect = CGRect(x: min(v[0], v[2]), y: min(v[1], v[3]), width: abs(v[2] - v[0]), height: abs(v[3] - v[1]))
            guard abs(rect.minX - b.minX) < 1.5, abs(rect.minY - b.minY) < 1.5, abs(rect.width - b.width) < 2 else { continue }
            var a: CGPDFDictionaryRef?
            if CGPDFDictionaryGetDictionary(d, "A", &a), let a { return name(a, "D") }
            return name(d, "Dest")
        }
        return nil
    }

    private static func name(_ d: CGPDFDictionaryRef, _ key: String) -> String? {
        var s: CGPDFStringRef?
        if CGPDFDictionaryGetString(d, key, &s), let s { return CGPDFStringCopyTextString(s) as String? }
        var n: UnsafePointer<CChar>?
        if CGPDFDictionaryGetName(d, key, &n), let n { return String(cString: n) }
        return nil
    }

    // MARK: 取出条目

    /// 这个链接指向的参考文献；不是引用链接时返回 nil
    public static func entry(for ann: PDFAnnotation, destination: PDFDestination) -> PDFReferenceEntry? {
        let name = destinationName(ann)
        // 名称明确是图表、公式、章节等：不是引用
        if let name, !name.lowercased().hasPrefix("cite"), name.range(of: #"^(figure|table|equation|section|subsection|subsubsection|appendix|algorithm|theorem|lemma|page|footnote|Hfootnote|Item|ALG|lstlisting|chapter|AMS)"#, options: [.regularExpression, .caseInsensitive]) != nil { return nil }
        guard let text = entryText(at: destination) else { return nil }
        let e = parse(text)
        let certain = name?.lowercased().hasPrefix("cite") == true
        guard certain ? e.text.count >= 20 : looksLikeReference(e) else { return nil }
        return e
    }

    static func looksLikeReference(_ e: PDFReferenceEntry) -> Bool {
        (40...6000).contains(e.text.count) && e.title != nil && (e.year != nil || e.arxivId != nil || e.doi != nil)
            && e.text.contains(",") && e.text.range(of: #"^(Figure|Fig\.|Table|Algorithm|Theorem|Lemma|Section|图|表)"#, options: .regularExpression) == nil
    }

    /// 目标位置处的一条文字：从目标所在的行开始，到下一条之前；条目跨栏、跨页时接着取
    static func entryText(at dest: PDFDestination) -> String? {
        guard let page = dest.page else { return nil }
        let box = page.bounds(for: .cropBox)
        let none = CGFloat(kPDFDestinationUnspecifiedValue)
        let top = dest.point.y
        guard top.isFinite, top != none, top <= box.maxY + 1, top > box.minY else { return nil }
        // 双栏时只看目标所在的一栏
        let two = isTwoColumn(page)
        let px = dest.point.x
        let right = two && px.isFinite && px != none && px > box.midX - 12
        let x0 = right ? box.midX - 4 : box.minX
        let x1 = two && !right ? box.midX + 4 : box.maxX
        let height = top + 4 - box.minY
        guard height > 8 else { return nil }
        var lines = textLines(page, CGRect(x: x0, y: top + 4 - height, width: x1 - x0, height: height))
        // 目标通常在首行的上沿；落在上一条的最后一行里时跳过那一行
        if lines.count > 1, lines[0].rect.midY > top + 1 { lines.removeFirst() }
        guard let first = lines.first else { return nil }
        var kept = [first]
        var pitch: CGFloat?
        var ended = false
        for k in lines.indices.dropFirst() {
            let l = lines[k], prev = lines[k - 1]
            let gap = prev.rect.midY - l.rect.midY
            let atMargin = l.rect.minX <= first.rect.minX + 2
            ended = true
            if startsWithLabel(l.text), atMargin { break }
            // 悬挂缩进：续行比首行靠右，回到左边界就是下一条
            if atMargin, kept.contains(where: { $0.rect.minX > first.rect.minX + 4 }) { break }
            if let pitch, gap > pitch * 1.3 { break }
            if pitch == nil, kept.count == 1, gap > first.rect.height * 1.9 { break }
            if pitch == nil || gap < pitch! { pitch = gap }
            kept.append(l)
            ended = false
            if kept.count >= 60 { ended = true; break }
        }
        // 到了这一栏的末尾还没写完（没有句号）：接着取下一栏 / 下一页开头
        var tail: [String] = []
        let bottom = kept.last!.rect.minY
        if !(kept.last!.text.hasSuffix(".")) || !ended && kept.count == 1, bottom < box.minY + box.height * 0.2 {
            let labelled = startsWithLabel(first.text)
            if two, !right {
                tail = continuation(page, CGRect(x: box.midX - 4, y: box.minY, width: box.width / 2 + 4, height: box.height), labelled: labelled)
            } else if let doc = page.document, let next = doc.page(at: doc.index(for: page) + 1) {
                let b = next.bounds(for: .cropBox)
                tail = continuation(next, CGRect(x: b.minX, y: b.minY, width: isTwoColumn(next) ? b.width / 2 + 4 : b.width, height: b.height), labelled: labelled)
            }
        }
        // 页脚的页码不算
        var texts = kept.map(\.text)
        while texts.count > 1, texts.last!.allSatisfy(\.isNumber) { texts.removeLast() }
        return join(texts + tail)
    }

    /// 页面中线附近的文字远少于左侧四分之一处：双栏（只有几行字的末页也适用）
    static func isTwoColumn(_ page: PDFPage) -> Bool {
        let box = page.bounds(for: .cropBox)
        func count(_ x: CGFloat) -> Int {
            (page.selection(for: CGRect(x: x - 4, y: box.minY, width: 8, height: box.height))?.string ?? "").filter { !$0.isWhitespace }.count
        }
        let side = count(box.minX + box.width * 0.28)
        return side >= 3 && Double(count(box.midX)) < Double(side) * 0.35
    }

    /// 区域里的文字行，从上到下。PDFKit 会把一行拆成几段、而且顺序不定，这里按纵向位置重新拼成行
    static func textLines(_ page: PDFPage, _ area: CGRect) -> [(text: String, rect: CGRect)] {
        guard let sel = page.selection(for: area) else { return [] }
        var rows: [[(text: String, rect: CGRect)]] = []
        for l in sel.selectionsByLine() {
            let t = (l.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let r = l.bounds(for: page)
            guard !t.isEmpty, r.height > 2 else { continue }
            if let i = rows.lastIndex(where: { abs($0[0].rect.midY - r.midY) < min($0[0].rect.height, r.height) * 0.5 }) {
                rows[i].append((t, r))
            } else {
                rows.append([(t, r)])
            }
        }
        return rows.map { row in
            let s = row.sorted { $0.rect.minX < $1.rect.minX }
            return (s.map(\.text).joined(separator: " "), s.dropFirst().reduce(s[0].rect) { $0.union($1.rect) })
        }.sorted { $0.rect.midY > $1.rect.midY }
    }

    /// 一栏开头、属于上一条的几行
    static func continuation(_ page: PDFPage, _ area: CGRect, labelled: Bool) -> [String] {
        var lines = textLines(page, area)
        // 去掉页眉、页码：第一行和正文之间的间距明显更大
        for _ in 0..<2 where lines.count > 3 {
            let a = lines[0].rect.midY - lines[1].rect.midY, b = lines[1].rect.midY - lines[2].rect.midY
            if a > b * 2.4 || lines[0].text.allSatisfy(\.isNumber) { lines.removeFirst() } else { break }
        }
        guard !lines.isEmpty else { return [] }
        let margin = lines.prefix(30).map(\.rect.minX).min() ?? area.minX
        let hanging = lines.prefix(30).contains { $0.rect.minX > margin + 4 }
        var out: [String] = []
        for l in lines.prefix(60) {
            if labelled ? startsWithLabel(l.text) : (!hanging || l.rect.minX <= margin + 2) { return out }
            out.append(l.text)
        }
        return []
    }

    static func startsWithLabel(_ s: String) -> Bool {
        s.range(of: #"^(\[[^\]]{1,14}\]|\d{1,3}\.\s)"#, options: .regularExpression) != nil
    }

    /// 拼接断行：去掉行尾连字符
    static func join(_ lines: [String]) -> String {
        var out = ""
        for l in lines {
            if out.hasSuffix("-"), let c = l.first, c.isLowercase { out.removeLast(); out += l } else { out += out.isEmpty ? l : " " + l }
        }
        return out.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression).trimmingCharacters(in: .whitespaces)
    }

    // MARK: 解析

    private static func first(_ pattern: String, in s: String, group: Int = 1) -> String? {
        guard let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return nil }
        let ns = s as NSString
        guard let m = re.firstMatch(in: s, range: NSRange(location: 0, length: ns.length)), m.range(at: group).location != NSNotFound else { return nil }
        return ns.substring(with: m.range(at: group))
    }

    public static func parse(_ raw: String) -> PDFReferenceEntry {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let body = text.replacingOccurrences(of: #"^(\[[^\]]{1,14}\]|\d{1,3}\.)\s*"#, with: "", options: .regularExpression)
        var e = PDFReferenceEntry(text: text)
        // 网址、编号在断行处可能多出空格
        let compact = body.replacingOccurrences(of: #"(?<=[/.:\d])\s+(?=[\d/])"#, with: "", options: .regularExpression)
        e.arxivId = first(#"(?:arxiv[:\s.]*(?:preprint\s+arxiv[:\s]*)?|arxiv\.org/(?:abs|pdf)/|\babs/)(\d{4}\.\d{4,5})"#, in: compact)
            ?? first(#"arxiv[:\s]*([a-z\-]{2,12}(?:\.[A-Z]{2})?/\d{7})"#, in: compact)
        e.doi = first(#"\b(10\.\d{4,9}/[^\s,;]+[^\s,;.)])"#, in: body)
        let withoutIds = body.replacingOccurrences(of: #"\d{4}\.\d{4,5}"#, with: " ", options: .regularExpression)
        e.year = first(#"\b((?:19[5-9]|20[0-4])\d)[a-z]?\b(?!.*\b(?:19[5-9]|20[0-4])\d[a-z]?\b)"#, in: withoutIds).flatMap { Int($0) }
        e.title = title(body)
        return e
    }

    static func title(_ body: String) -> String? {
        func valid(_ s: String) -> String? {
            let t = s.replacingOccurrences(of: #",\s*\(?(19|20)\d{2}[a-z]?\)?[.\s]*$"#, with: "", options: .regularExpression)
                .trimmingCharacters(in: CharacterSet(charactersIn: " ,.;:“”\"'‘’"))
            // 有些 PDF 的文字没有空格，较长的也算标题
            guard (8...300).contains(t.count), !t.contains("://"), t.count >= 20 || t.split(separator: " ").count >= 2 || t.unicodeScalars.contains(where: { $0.value >= 0x2E80 }) else { return nil }
            return t
        }
        if let q = first(#"[“"]([^”"]{8,300}?)[”"]"#, in: body), let t = valid(q) { return t }
        // Springer：作者以“N.:”结尾
        if let r = body.range(of: #"\b[A-Z]\.:\s+"#, options: .regularExpression) {
            let rest = String(body[r.upperBound...])
            if let t = valid(sentences(rest).first ?? "") { return t }
        }
        var parts = sentences(body)
        guard parts.count >= 2 else { return nil }
        parts.removeFirst()
        // ACL / ACM：作者后面先是年份
        while let p = parts.first, p.range(of: #"^\(?(19|20)\d{2}[a-z]?\)?$"#, options: .regularExpression) != nil { parts.removeFirst() }
        return parts.first.flatMap(valid)
    }

    /// 按句号切分，但不在人名缩写（A. Vaswani）处切开
    static func sentences(_ s: String) -> [String] {
        guard let re = try? NSRegularExpression(pattern: #"(?:(?<=[\p{Ll}\d\)’'\]”]{2})|(?<=[\p{Lu}]{2})|(?<=\P{L}(?!Jr|Sr|St|Dr|Mr|Ms)\p{Lu}\p{Ll}))\.\s+(?=\S)|(?<=[?!])\s+(?=\p{Lu})"#) else { return [s] }
        let ns = s as NSString
        var out: [String] = []
        var cursor = 0
        for m in re.matches(in: s, range: NSRange(location: 0, length: ns.length)) {
            out.append(ns.substring(with: NSRange(location: cursor, length: m.range.location - cursor)))
            cursor = m.range.location + m.range.length
        }
        out.append(ns.substring(from: cursor))
        return out.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }
}
