import Foundation
import PDFKit

/// 一份 PDF 里每个段落（翻译单元）覆盖的文字范围。
///
/// 用途：鼠标停在某处时知道是哪一段、把整段标出来，以及“看这一段的译文 / 原文”。
/// 和 `PDFAligner` 一样用归一化文字匹配：先找段落开头，再找段落结尾，中间的公式不影响。
public struct ParagraphMap: Sendable {
    /// 某一页上的一段连续文字（`page.string` 中的 UTF-16 范围）
    public struct Piece: Sendable, Hashable {
        public var page: Int
        public var location: Int
        public var length: Int
        public var end: Int { location + length }
        public init(page: Int, location: Int, length: Int) {
            self.page = page
            self.location = location
            self.length = length
        }
    }

    /// 单元编号 → 覆盖的文字（可能跨页）
    public let pieces: [Int: [Piece]]
    private let byPage: [Int: [(start: Int, end: Int, unit: Int)]]

    public init(pieces: [Int: [Piece]]) {
        self.pieces = pieces
        var m: [Int: [(Int, Int, Int)]] = [:]
        for (unit, list) in pieces { for p in list { m[p.page, default: []].append((p.location, p.end, unit)) } }
        byPage = m.mapValues { $0.sorted { ($0.0, $0.1) < ($1.0, $1.1) } }
    }

    public var isEmpty: Bool { pieces.isEmpty }

    /// 页面上第 index 个字符属于哪一段；范围重叠时取最短的
    public func unit(page: Int, index: Int) -> Int? {
        var best: (length: Int, unit: Int)?
        for r in byPage[page] ?? [] {
            if r.start > index { break }
            if index < r.end, best == nil || r.end - r.start < best!.length { best = (r.end - r.start, r.unit) }
        }
        return best?.unit
    }

    /// 某一页上各段落占据的行，用来判断鼠标在哪一段上
    public func lines(on page: PDFPage, index: Int) -> ParagraphLines {
        ParagraphLines(byPage[index] ?? [], page: page)
    }

    /// - Parameter texts: 按阅读顺序排列的段落（LaTeX 文本；原文或译文）
    public static func build(_ index: PDFTextIndex, texts: [(unit: Int, latex: String)]) -> ParagraphMap {
        let t = index.text
        var found: [(unit: Int, start: Int, end: Int?, expected: Int)] = []
        let heads = PDFAligner.locate(texts.map { PDFAligner.needle($0.latex) }, in: t)
        for (i, item) in texts.enumerated() {
            guard let r = heads[i] else { continue }
            let start = r.location
            // 段落正文（不含公式）的长度，用来限制结尾的搜索范围
            let expected = PDFAligner.plainRuns(item.latex).reduce(0) { $0 + (PDFAligner.normalize($1) as NSString).length }
            let limit = expected * 2 + 500
            var end: Int?
            if let tail = PDFAligner.tailNeedle(item.latex) {
                let from = max(start, start + expected - (tail as NSString).length - 40)
                if let e = t.find(tail, from: from, window: limit) ?? t.find(tail, from: start, window: limit) { end = e.location + e.length }
            }
            found.append((item.unit, start, end, expected))
        }
        var out: [Int: [Piece]] = [:]
        for (k, f) in found.enumerated() {
            let next = k + 1 < found.count ? found[k + 1].start : t.length
            // 找不到结尾时按正文长度估计；任何情况下都不越过下一段的开头
            let end = min(f.end ?? (f.start + max(f.expected, 12)), max(next, f.start + 1))
            let list = index.pieces(f.start..<max(end, f.start + 1))
            if !list.isEmpty { out[f.unit] = list }
        }
        return ParagraphMap(pieces: out)
    }
}

/// 一页上各段落占据的行。
///
/// 不用 `PDFPage.characterIndex(at:)`：它的编号和 `page.string` 不一致（不计换行，有的字体连空格也不计），
/// 行数一多就差几十个字符。这里按位置判断，和系统版本无关。
public struct ParagraphLines: Sendable {
    let lines: [(unit: Int, rect: CGRect)]

    init(_ pieces: [(start: Int, end: Int, unit: Int)], page: PDFPage) {
        var out: [(Int, CGRect)] = []
        for p in pieces {
            for line in page.selection(for: NSRange(location: p.start, length: max(1, p.end - p.start)))?.selectionsByLine() ?? [] {
                let b = line.bounds(for: page)
                if b.width > 0.5, b.height > 0.5 { out.append((p.unit, b)) }
            }
        }
        lines = out
    }

    /// 行与行之间的空白算离得最近的一行；同一行里既有小标题又有正文时，取更窄的那段
    public func unit(at p: CGPoint) -> Int? {
        var best: (distance: CGFloat, width: CGFloat, unit: Int)?
        for l in lines where p.x >= l.rect.minX - 4 && p.x <= l.rect.maxX + 4 {
            let d = max(0, l.rect.minY - p.y, p.y - l.rect.maxY)
            guard d <= max(3, l.rect.height * 0.45) else { continue }
            if best == nil || (d, l.rect.width) < (best!.distance, best!.width) { best = (d, l.rect.width, l.unit) }
        }
        return best?.unit
    }
}

/// 一份 PDF 的归一化全文索引：忽略空格、断行、连字符、大小写和重音
public struct PDFTextIndex: @unchecked Sendable {
    let text: PDFAligner.NormalizedText

    public init(_ doc: PDFDocument) { text = PDFAligner.NormalizedText(doc) }

    /// 能不能提取出汉字（字体没嵌好、编译成方块的 PDF 提取不出来）
    public var containsCJK: Bool { (text.text as String).unicodeScalars.contains { (0x4E00...0x9FFF).contains($0.value) } }

    /// 归一化文本中的范围 → 各页上的文字范围
    func pieces(_ r: Range<Int>) -> [ParagraphMap.Piece] {
        guard r.lowerBound >= 0, r.upperBound <= text.pages.count, !r.isEmpty else { return [] }
        var out: [ParagraphMap.Piece] = []
        var i = r.lowerBound
        while i < r.upperBound {
            let page = text.pages[i]
            var lo = text.locations[i], hi = lo
            while i < r.upperBound, text.pages[i] == page {
                lo = min(lo, text.locations[i])
                hi = max(hi, text.locations[i])
                i += 1
            }
            out.append(.init(page: Int(page), location: Int(lo), length: Int(hi - lo) + 1))
        }
        return out
    }

    /// 在全文里找一句话。先整句匹配；不成功时按小片段投票（公式、断词造成的差异不影响）。
    /// 找不到时返回 nil，调用方应当如实告诉用户“没有在原文找到”
    public func locate(_ quote: String) -> [ParagraphMap.Piece]? {
        let q = PDFAligner.plainRuns(quote).map(PDFAligner.normalize).joined()
        let n = (q as NSString).length
        let wide = q.unicodeScalars.contains { $0.value >= 0x2E80 }
        guard n >= (wide ? 5 : 12) else { return nil }
        if let r = text.find(q, from: 0, window: text.length) { return pieces(r.location..<(r.location + r.length)) }
        // 片段投票
        let k = wide ? 6 : 14, step = wide ? 3 : 7
        guard n >= k * 2 else { return nil }
        var starts: [Int] = []
        var grams = 0
        var i = 0
        let ns = q as NSString
        while i + k <= n {
            grams += 1
            let g = ns.substring(with: NSRange(location: i, length: k))
            var from = 0, hits = 0
            while hits < 4, let r = text.find(g, from: from, window: text.length) {
                starts.append(r.location - i)
                from = r.location + 1
                hits += 1
            }
            i += step
        }
        guard grams > 0, !starts.isEmpty else { return nil }
        starts.sort()
        // 起点相近的片段归为一簇，取最大的一簇
        let slack = max(30, n / 3)
        var best = (count: 0, start: 0)
        var lo = 0
        for hi in starts.indices {
            while starts[hi] - starts[lo] > slack { lo += 1 }
            if hi - lo + 1 > best.count { best = (hi - lo + 1, starts[lo]) }
        }
        guard Double(best.count) >= max(2, Double(grams) * 0.5) else { return nil }
        let a = max(0, best.start)
        return pieces(a..<min(text.length, a + n))
    }
}

extension PDFAligner {
    /// 取一段文字结尾适合定位的部分
    static func tailNeedle(_ latex: String) -> String? {
        for run in plainRuns(latex).reversed() {
            let n = normalize(run)
            var weight = 0
            var taken: [Unicode.Scalar] = []
            for u in n.unicodeScalars.reversed() {
                weight += u.value >= 0x2E80 ? 3 : 1
                taken.append(u)
                if weight >= 36 { break }
            }
            if weight >= 15 {
                var v = String.UnicodeScalarView()
                v.append(contentsOf: taken.reversed())
                return String(v)
            }
        }
        return nil
    }

    /// 段落的原文或译文（用于建立段落地图）
    public static func texts(from doc: SegmentedDocument, translated: Bool) -> [(unit: Int, latex: String)] {
        doc.units.filter { $0.kind != .caption && (!translated || ($0.state == .done && $0.translation != nil)) }
            .sorted { $0.id < $1.id }
            .map { ($0.id, translated ? ($0.translation ?? "") : $0.source) }
    }
}
