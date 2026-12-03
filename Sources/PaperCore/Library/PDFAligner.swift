import Foundation
import PDFKit

/// 原文 PDF 与中文 PDF 之间的段落级对齐。
///
/// 两份 PDF 分页不同，按页码比例同步滚动会越滚越偏。这里用翻译单元做锚点：
/// 在原文 PDF 里找每段英文开头的一小段文字，在中文 PDF 里找对应译文的开头，
/// 得到一组 (原文位置, 中文位置) 对，滚动时在锚点之间分段线性插值。
/// 找不到的段落直接跳过，锚点越多越准；一个都找不到时退回按页码比例。
public struct PDFAlignment: Sendable {
    public enum Side: Sendable { case a, b }

    /// PDF 中的一个位置
    public struct Spot: Sendable, Hashable {
        public var page: Int
        /// 页内自上而下的比例（0...1）
        public var offset: Double
        /// 段落开头在页面上的水平位置（0...1，自左向右），用于区分双栏
        public var x: Double
        /// 匹配文字在 page.string 中的范围（UTF-16）
        public var location: Int
        public var length: Int
        public var position: Double { Double(page) + offset }

        public init(page: Int, offset: Double, x: Double = 0.1, location: Int, length: Int) {
            self.page = page
            self.offset = offset
            self.x = x
            self.location = location
            self.length = length
        }
    }

    public struct Anchor: Sendable, Hashable {
        public var unit: Int
        public var a: Spot
        public var b: Spot
        public func spot(_ side: Side) -> Spot { side == .a ? a : b }
    }

    /// 按阅读顺序排列的全部锚点（点击定位用）
    public var anchors: [Anchor]
    public var pageCountA: Int
    public var pageCountB: Int
    /// 滚动同步用的控制点：两侧的纵向位置都单调递增的最长锚点链。
    /// 双栏排版时阅读顺序会从左栏底部跳回右栏顶部，这些“回跳”的锚点不能用于纵向插值
    public let scrollAnchors: [Anchor]
    /// 每一侧有哪些页面是双栏的
    private let twoColumnA: Set<Int>
    private let twoColumnB: Set<Int>

    public init(anchors: [Anchor], pageCountA: Int, pageCountB: Int) {
        self.anchors = anchors
        self.pageCountA = pageCountA
        self.pageCountB = pageCountB
        scrollAnchors = Self.monotoneChain(anchors)
        twoColumnA = Set(anchors.filter { $0.a.x > 0.45 }.map(\.a.page))
        twoColumnB = Set(anchors.filter { $0.b.x > 0.45 }.map(\.b.page))
    }

    public var isUsable: Bool { !scrollAnchors.isEmpty && pageCountA > 0 && pageCountB > 0 }

    /// 两侧位置都严格递增的最长子序列（O(n²)，锚点通常只有几百个）
    static func monotoneChain(_ anchors: [Anchor]) -> [Anchor] {
        let list = anchors.sorted { $0.a.position < $1.a.position }
        guard !list.isEmpty else { return [] }
        var len = Array(repeating: 1, count: list.count)
        var prev = Array(repeating: -1, count: list.count)
        for i in list.indices {
            for j in 0..<i where list[j].a.position < list[i].a.position - 1e-6 && list[j].b.position < list[i].b.position - 1e-6 && len[j] + 1 > len[i] {
                len[i] = len[j] + 1
                prev[i] = j
            }
        }
        var k = len.indices.max { len[$0] < len[$1] }!
        var chain: [Anchor] = []
        while k >= 0 { chain.append(list[k]); k = prev[k] }
        return chain.reversed()
    }

    /// 把 `side` 一侧的位置（页码 + 页内比例）映射到另一侧
    public func map(_ position: Double, from side: Side) -> Double {
        let srcCount = Double(side == .a ? pageCountA : pageCountB)
        let dstCount = Double(side == .a ? pageCountB : pageCountA)
        guard srcCount > 0, dstCount > 0 else { return position }
        // 控制点：文档开头、各锚点、文档结尾
        var xs: [Double] = [0]
        var ys: [Double] = [0]
        for a in scrollAnchors {
            xs.append(a.spot(side).position)
            ys.append(a.spot(side == .a ? .b : .a).position)
        }
        if srcCount > xs.last! + 1e-6 { xs.append(srcCount); ys.append(max(ys.last!, dstCount)) }
        let p = min(max(0, position), xs.last!)
        var k = 1
        while k < xs.count - 1 && xs[k] < p { k += 1 }
        let x0 = xs[k - 1], x1 = xs[k], y0 = ys[k - 1], y1 = ys[k]
        let t = x1 > x0 ? (p - x0) / (x1 - x0) : 0
        return min(dstCount - 1e-6, y0 + (y1 - y0) * t)
    }

    /// 阅读顺序：页 → 栏 → 纵向位置
    private func readingKey(page: Int, x: Double, offset: Double, side: Side) -> (Int, Int, Double) {
        let twoColumn = (side == .a ? twoColumnA : twoColumnB).contains(page)
        return (page, twoColumn && x > 0.5 ? 1 : 0, offset)
    }

    /// 点击位置所在的段落：阅读顺序上，开头在点击位置之前的最后一个锚点
    /// - Parameters:
    ///   - x: 点击处的水平位置（0...1）
    public func anchor(containingPage page: Int, offset: Double, x: Double, side: Side) -> Anchor? {
        let click = readingKey(page: page, x: x, offset: offset + 0.004, side: side)
        var best: Anchor?
        var bestKey: (Int, Int, Double)?
        for a in anchors {
            let s = a.spot(side)
            let key = readingKey(page: s.page, x: s.x, offset: s.offset, side: side)
            if key <= click, bestKey == nil || key > bestKey! { best = a; bestKey = key }
        }
        return best
    }
}

public enum PDFAligner {
    /// 一段文本：原文（英文 LaTeX）与译文（中文 LaTeX）
    public struct Pair: Sendable {
        public var unit: Int
        public var source: String
        public var translation: String
        public init(unit: Int, source: String, translation: String) {
            self.unit = unit
            self.source = source
            self.translation = translation
        }
    }

    /// 从分段文件中取出可用于对齐的段落（已翻译的正文段落；图表标题在 PDF 中的位置不固定，跳过）
    public static func pairs(from doc: SegmentedDocument) -> [Pair] {
        doc.units.filter { $0.kind != .caption && $0.state == .done && $0.translation != nil }
            .sorted { $0.id < $1.id }
            .map { Pair(unit: $0.id, source: $0.source, translation: $0.translation ?? "") }
    }

    /// 计算对齐。两份文档应当是独立加载的实例（可在后台线程调用）
    public static func align(original: PDFDocument, translated: PDFDocument, pairs: [Pair]) -> PDFAlignment {
        let a = NormalizedText(original)
        let b = NormalizedText(translated)
        // 两侧各自定位，再取两侧都找到的段落
        let ra = locate(pairs.map { needle($0.source) }, in: a)
        let rb = locate(pairs.map { needle($0.translation) }, in: b)
        var anchors: [PDFAlignment.Anchor] = []
        for (i, pair) in pairs.enumerated() {
            guard let x = ra[i], let y = rb[i], let sa = a.spot(x, in: original), let sb = b.spot(y, in: translated) else { continue }
            anchors.append(.init(unit: pair.unit, a: sa, b: sb))
        }
        return PDFAlignment(anchors: anchors, pageCountA: original.pageCount, pageCountB: translated.pageCount)
    }

    /// 按顺序给出每段开头的文字，返回各自在全文中的位置。
    ///
    /// 同一段文字可能出现多次（目录、图注、附录里的重复），逐个往后找容易一次跳错就全部错位，
    /// 隔着很长的参考文献时也会找不到后面的附录。这里先找出全部候选位置，再取顺序一致的最长一条链。
    static func locate(_ needles: [String?], in text: NormalizedText) -> [NSRange?] {
        struct Candidate { var item: Int; var range: NSRange; var length = 1 }
        var list: [Candidate] = []
        for (i, n) in needles.enumerated() {
            guard let n else { continue }
            var from = 0
            for _ in 0..<40 {
                guard let r = text.find(n, from: from, window: text.length) else { break }
                list.append(Candidate(item: i, range: r))
                from = r.location + max(1, r.length)
            }
        }
        var out = [NSRange?](repeating: nil, count: needles.count)
        guard !list.isEmpty else { return out }
        // list 按段落顺序排列。段落之间要求位置不重叠
        for i in list.indices {
            var best = 0
            for j in 0..<i where list[j].length > best && list[j].item < list[i].item && NSMaxRange(list[j].range) <= list[i].range.location {
                best = list[j].length
            }
            list[i].length = best + 1
        }
        // 从后往前取；一样长时选离后一段最近的（标题靠近它下面的正文，而不是目录）
        let longest = list.map(\.length).max()!
        var next: Candidate?
        var k = longest
        while k > 0 {
            var pick: Candidate?
            for c in list where c.length == k {
                if let next, c.item >= next.item || NSMaxRange(c.range) > next.range.location { continue }
                if let p = pick {
                    if next == nil ? c.range.location < p.range.location : c.range.location > p.range.location { pick = c }
                } else {
                    pick = c
                }
            }
            guard let pick else { break }
            out[pick.item] = pick.range
            next = pick
            k -= 1
        }
        return out
    }

    // MARK: 文本处理

    /// 只保留字母和数字（统一大小写、去掉重音、展开连字），这样 PDF 里的断行、连字符、空格都不影响匹配
    static func normalizedScalars(_ scalar: Unicode.Scalar, into out: inout [Unicode.Scalar]) {
        if scalar.isASCII {
            let v = scalar.value
            if (0x30...0x39).contains(v) || (0x61...0x7A).contains(v) { out.append(scalar) }
            else if (0x41...0x5A).contains(v) { out.append(Unicode.Scalar(v + 32)!) }
            return
        }
        for d in String(scalar).decomposedStringWithCompatibilityMapping.unicodeScalars {
            switch d.properties.generalCategory {
            case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .otherLetter, .decimalNumber:
                for l in d.properties.lowercaseMapping.unicodeScalars { out.append(l) }
            default:
                break
            }
        }
    }

    static func normalize(_ s: String) -> String {
        var out: [Unicode.Scalar] = []
        out.reserveCapacity(s.unicodeScalars.count)
        for u in s.unicodeScalars { normalizedScalars(u, into: &out) }
        var r = String.UnicodeScalarView()
        r.append(contentsOf: out)
        return String(r)
    }

    /// 带格式的命令：保留其中的文字
    static let formattingCommands: Set<String> = [
        "textbf", "textit", "emph", "texttt", "textsc", "textrm", "textsf", "textup", "textmd", "textsl",
        "underline", "uline", "mbox", "text", "hbox", "sout", "bf", "it", "em", "rm", "sf", "tt", "sc",
        "small", "large", "Large", "footnotesize", "normalsize", "noindent", "relax", "xspace",
    ]

    /// 把一段 LaTeX 切成若干“纯文字片段”：占位符、未知命令处断开
    static func plainRuns(_ latex: String) -> [String] {
        let sep = "\u{1}"
        var s = latex.replacingOccurrences(of: #"\[\[M\d+\]\]"#, with: sep, options: .regularExpression)
        s = s.replacingOccurrences(of: #"(?<!\\)%[^\n]*"#, with: "", options: .regularExpression)
        s = s.replacingOccurrences(of: #"\$[^$]*\$"#, with: sep, options: .regularExpression)
        var out = ""
        let chars = Array(s)
        var i = 0
        while i < chars.count {
            let c = chars[i]
            if c == "\\" {
                guard i + 1 < chars.count else { break }
                let n = chars[i + 1]
                if n.isLetter {
                    var j = i + 1
                    var name = ""
                    while j < chars.count, chars[j].isLetter { name.append(chars[j]); j += 1 }
                    if j < chars.count, chars[j] == "*" { j += 1 }
                    // 单字母重音命令：\c{c}、\v{s}、\u{a}、\H{o}
                    if ["c", "v", "u", "H", "r", "k", "d", "b"].contains(name), j < chars.count, chars[j] == "{" {
                        i = j + 1
                        continue
                    }
                    out += formattingCommands.contains(name) ? "" : sep
                    i = j
                } else if "'\"^`~=.".contains(n) {
                    i += 2   // 重音：\'e → e
                } else if n == "\\" || ",;! ".contains(n) {
                    out += " "
                    i += 2
                } else {
                    i += 2   // \& \% \_ \# \$ \{ \}
                }
                continue
            }
            if c == "{" || c == "}" { i += 1; continue }
            if c == "~" { out += " "; i += 1; continue }
            out.append(c)
            i += 1
        }
        return out.components(separatedBy: sep)
    }

    /// 取一段文字开头适合用于定位的部分；中文字符更有区分度，权重更高
    static func needle(_ latex: String) -> String? {
        for run in plainRuns(latex) {
            let n = normalize(run)
            var weight = 0
            var taken = String.UnicodeScalarView()
            for u in n.unicodeScalars {
                weight += u.value >= 0x2E80 ? 3 : 1
                taken.append(u)
                if weight >= 48 { break }
            }
            if weight >= 18 { return String(taken) }
        }
        return nil
    }

    /// 一份 PDF 归一化后的全文，以及每个字符在原页面文字中的位置
    struct NormalizedText {
        let text: NSString
        var length: Int { text.length }
        /// 归一化文本的每个 UTF-16 单元 → (页, page.string 中的 UTF-16 位置)
        let pages: [Int32]
        let locations: [Int32]

        init(_ doc: PDFDocument) {
            var units: [UInt16] = []
            var pages: [Int32] = []
            var locations: [Int32] = []
            var buffer: [Unicode.Scalar] = []
            for p in 0..<doc.pageCount {
                guard let s = doc.page(at: p)?.string else { continue }
                var offset = 0
                for u in s.unicodeScalars {
                    buffer.removeAll(keepingCapacity: true)
                    PDFAligner.normalizedScalars(u, into: &buffer)
                    for r in buffer {
                        for cu in r.utf16 {
                            units.append(cu)
                            pages.append(Int32(p))
                            locations.append(Int32(offset))
                        }
                    }
                    offset += u.utf16.count
                }
            }
            text = String(decoding: units, as: UTF16.self) as NSString
            self.pages = pages
            self.locations = locations
        }

        func find(_ needle: String, from cursor: Int, window: Int) -> NSRange? {
            guard cursor < length else { return nil }
            let end = min(length, cursor + window)
            let r = text.range(of: needle, options: .literal, range: NSRange(location: cursor, length: end - cursor))
            return r.location == NSNotFound ? nil : r
        }

        func spot(_ r: NSRange, in doc: PDFDocument) -> PDFAlignment.Spot? {
            guard r.length > 0, r.location + r.length <= pages.count else { return nil }
            let pageIndex = Int(pages[r.location])
            let start = Int(locations[r.location])
            let lastIndex = r.location + r.length - 1
            // 跨页时只取本页部分
            var endLoc = start + 1
            if Int(pages[lastIndex]) == pageIndex { endLoc = Int(locations[lastIndex]) + 1 }
            guard let page = doc.page(at: pageIndex) else { return nil }
            let box = page.bounds(for: .cropBox)
            guard box.height > 0 else { return nil }
            // 用开头几个字符的位置作为段落起点
            let head = NSRange(location: start, length: max(1, min(endLoc - start, 6)))
            guard let sel = page.selection(for: head) else { return nil }
            let rect = sel.bounds(for: page)
            guard rect.height > 0, rect.maxY.isFinite else { return nil }
            let offset = min(1, max(0, (box.maxY - rect.maxY) / box.height))
            let x = min(1, max(0, (rect.minX - box.minX) / box.width))
            return PDFAlignment.Spot(page: pageIndex, offset: Double(offset), x: Double(x), location: start, length: max(1, endLoc - start))
        }
    }
}
