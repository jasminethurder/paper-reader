import Foundation
import PDFKit

/// 一篇论文的参考文献里认得出来的东西：arXiv 编号，和去掉空格标点后的文字（用来找标题）
public struct ReferenceDigest: Sendable, Equatable {
    public var arxivIds: Set<String>
    var text: [UInt8]

    /// raw 可以是 LaTeX，也可以是从 PDF 提取的文字
    public init(_ raw: String) {
        arxivIds = []
        let ns = raw as NSString, whole = NSRange(location: 0, length: ns.length)
        // 前四位是年月，排除 DOI 里长得像的数字；arXiv 自己的 DOI（10.48550/arXiv.2303.04137）要认出来
        for m in Self.newId.matches(in: raw, range: whole) { arxivIds.insert(ns.substring(with: m.range)) }
        for m in Self.oldId.matches(in: raw, range: whole) { arxivIds.insert(ns.substring(with: m.range(at: 1))) }
        text = Array(PDFAligner.normalize(ReferenceDigest.bare(raw)).utf8)
    }

    /// 去掉 LaTeX 命令的名字，留下花括号里的文字
    static func bare(_ s: String) -> String {
        guard s.contains("\\") else { return s }
        return s.replacingOccurrences(of: #"\\[a-zA-Z]+\*?"#, with: " ", options: .regularExpression)
    }

    init(arxivIds: Set<String>, text: [UInt8]) {
        self.arxivIds = arxivIds
        self.text = text
    }

    private static let newId = try! NSRegularExpression(pattern: #"(?:(?<![\d.])|(?<=(?i:arxiv)\.))[0-3]\d(?:0[1-9]|1[0-2])\.\d{4,5}(?!\d)"#)
    private static let oldId = try! NSRegularExpression(pattern: #"(?<![a-z/-])((?:astro-ph|cond-mat|gr-qc|hep-ex|hep-lat|hep-ph|hep-th|math-ph|nlin|nucl-ex|nucl-th|physics|quant-ph|math|cs|stat|q-bio|q-fin|cmp-lg)/\d{7})(?!\d)"#)
}

/// 参考文献的来源：LaTeX 的 .bbl 最干净，其次是 .bib，都没有时从 PDF 末尾取
public enum ReferenceText {
    public static func load(_ files: PaperFiles) -> String? {
        let (bbl, bib, tex) = sources(files.sourceDir)
        let compiled = bbl.compactMap { TextFile.read($0) }.joined(separator: "\n")
        if compiled.count > 200 { return compiled }
        let texts = tex.compactMap { TextFile.read($0) }
        if let i = texts.firstIndex(where: { $0.contains("\\begin{thebibliography}") }), let r = texts[i].range(of: "\\begin{thebibliography}") { return String(texts[i][r.lowerBound...]) }
        if !bib.isEmpty {
            let s = cited(texts.joined(separator: "\n"), in: bib.compactMap { TextFile.read($0) }.joined(separator: "\n"))
            if s.count > 100 { return s }
        }
        return fromPDF(files.originalPDF)
    }

    /// 用到的文件里最新的修改时间，变了才重新提取
    static func token(_ files: PaperFiles) -> String {
        var st = stat()
        let pdf = stat(files.originalPDF.path, &st) == 0 ? "\(st.st_size)/\(st.st_mtimespec.tv_sec)" : "-"
        let src = stat(files.sourceDir.path, &st) == 0 ? "\(st.st_mtimespec.tv_sec)" : "-"
        // 最前面是提取规则的版本，规则改了也重新提取
        return "2|" + pdf + "|" + src
    }

    private static func sources(_ dir: URL) -> (bbl: [URL], bib: [URL], tex: [URL]) {
        var out: ([URL], [URL], [URL]) = ([], [], [])
        guard let e = FileManager.default.enumerator(at: dir, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { return out }
        var seen = 0
        for case let u as URL in e {
            seen += 1
            if seen > 4000 { break }
            guard ["bbl", "bib", "tex"].contains(u.pathExtension.lowercased()), LibraryTextSearch.isLocal(u) else { continue }
            switch u.pathExtension.lowercased() {
            case "bbl": out.0.append(u)
            case "bib": out.1.append(u)
            default: out.2.append(u)
            }
        }
        return out
    }

    /// .bib 常常是整个课题组的文献库：只留正文真正引用了的条目
    static func cited(_ tex: String, in bib: String) -> String {
        let ns = tex as NSString
        var keys = Set<String>()
        for m in cite.matches(in: tex, range: NSRange(location: 0, length: ns.length)) {
            for k in ns.substring(with: m.range(at: 1)).split(separator: ",") { keys.insert(k.trimmingCharacters(in: .whitespacesAndNewlines)) }
        }
        if keys.contains("*") { return bib }
        return bib.components(separatedBy: "\n@").filter { e in
            guard let a = e.firstIndex(of: "{"), let b = e[a...].firstIndex(of: ",") else { return false }
            return keys.contains(e[e.index(after: a)..<b].trimmingCharacters(in: .whitespacesAndNewlines))
        }.joined(separator: "\n")
    }

    private static let cite = try! NSRegularExpression(pattern: #"\\(?:[a-zA-Z]*cite[a-zA-Z]*)\*?(?:\[[^\]]*\]){0,2}\{([^}]+)\}"#)

    static func fromPDF(_ url: URL) -> String? {
        guard LibraryTextSearch.isLocal(url), let doc = PDFDocument(url: url) else { return nil }
        // 从后往前找“References”标题；后面可能还有附录，一起带上
        var pages: [String] = []
        for i in stride(from: doc.pageCount - 1, through: max(0, doc.pageCount - 80), by: -1) {
            let t = autoreleasepool { doc.page(at: i)?.string ?? "" }
            if let r = t.range(of: #"(?m)^\s*(?:\d{1,2}\.?\s+|[A-Z]\.?\s+)?(?:References|REFERENCES|Bibliography|BIBLIOGRAPHY|参\s*考\s*文\s*献)\s*$"#, options: .regularExpression) {
                pages.append(String(t[r.upperBound...]))
                return pages.reversed().joined(separator: "\n")
            }
            pages.append(t)
        }
        // 没有标题：取后一半
        return pages.isEmpty ? nil : pages.prefix(max(1, pages.count / 2)).reversed().joined(separator: "\n")
    }

    /// 取出（或读缓存里的）摘要。缓存放在应用自己的目录，不动文献库
    public static func digest(_ id: String, files: PaperFiles, cache: URL?) -> ReferenceDigest? {
        let token = token(files)
        let file = cache?.appendingPathComponent(StableHash.hex(id, bytes: 12) + ".txt")
        if let file, let s = TextFile.read(file) {
            let l = s.split(separator: "\n", maxSplits: 2, omittingEmptySubsequences: false)
            if l.count == 3, l[0] == token[...] { return l[1].isEmpty && l[2].isEmpty ? nil : ReferenceDigest(arxivIds: Set(l[1].split(separator: " ").map(String.init)), text: Array(l[2].utf8)) }
        }
        let d = load(files).map(ReferenceDigest.init)
        if let file {
            try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            let text = d.map { String(decoding: $0.text.prefix(400_000), as: UTF8.self) } ?? ""
            try? TextFile.write([token, d?.arxivIds.sorted().joined(separator: " ") ?? "", text].joined(separator: "\n"), to: file)
        }
        return d
    }
}

/// 在参考文献里找文献库中的论文。不论库里有多少篇，每份参考文献只扫描一遍
public struct TitleIndex: Sendable {
    private var byArxiv: [String: String] = [:]
    /// 标题开头 16 个字节 → 完整标题
    private var byHead: [SIMD2<UInt64>: [(id: String, needle: [UInt8])]] = [:]

    public init(_ papers: [Paper]) {
        for p in papers {
            if let a = p.arxivId { byArxiv[a] = p.id }
            for n in Self.needles(p.title) { byHead[Self.head(n, 0), default: []].append((p.id, n)) }
        }
    }

    /// 完整标题；冒号后面足够长时，只有后半段也算（前半段常常是公式或缩写，写法不一）
    static func needles(_ title: String) -> [[UInt8]] {
        let full = Array(PDFAligner.normalize(ReferenceDigest.bare(title)).utf8)
        var out = full.count >= 16 ? [full] : []
        if let i = title.firstIndex(where: { $0 == ":" || $0 == "：" }) {
            let tail = Array(PDFAligner.normalize(ReferenceDigest.bare(String(title[title.index(after: i)...]))).utf8)
            if tail.count >= 28 { out.append(tail) }
        }
        return out
    }

    @inline(__always) private static func head(_ b: [UInt8], _ i: Int) -> SIMD2<UInt64> {
        b.withUnsafeBytes { p in SIMD2(p.loadUnaligned(fromByteOffset: i, as: UInt64.self), p.loadUnaligned(fromByteOffset: i + 8, as: UInt64.self)) }
    }

    /// 这份参考文献引用了库里的哪几篇
    public func matches(_ d: ReferenceDigest, excluding own: String) -> Set<String> {
        var out = Set(d.arxivIds.compactMap { byArxiv[$0] })
        let n = d.text.count
        if n >= 16, !byHead.isEmpty {
            // 先用首字节对照表挡掉大多数位置
            var first = [Bool](repeating: false, count: 65536)
            for k in byHead.keys { first[Int(k.x & 0xFFFF)] = true }
            d.text.withUnsafeBytes { p in
                for i in 0...(n - 16) where first[Int(p.loadUnaligned(fromByteOffset: i, as: UInt16.self))] {
                    let k = SIMD2(p.loadUnaligned(fromByteOffset: i, as: UInt64.self), p.loadUnaligned(fromByteOffset: i + 8, as: UInt64.self))
                    guard let list = byHead[k] else { continue }
                    for c in list where i + c.needle.count <= n && c.needle.withUnsafeBytes({ memcmp($0.baseAddress!, p.baseAddress! + i, c.needle.count) == 0 }) { out.insert(c.id) }
                }
            }
        }
        out.remove(own)
        return out
    }
}

// MARK: - 关系图

/// 文献库里论文之间的联系
public struct PaperGraph: Sendable, Equatable {
    public enum Kind: Int, Sendable, Comparable {
        case similar, coauthor, cites
        public static func < (a: Kind, b: Kind) -> Bool { a.rawValue < b.rawValue }
        public var label: String {
            switch self {
            case .cites: return "引用"
            case .coauthor: return "共同作者"
            case .similar: return "内容相近"
            }
        }
    }
    public struct Edge: Sendable, Equatable {
        /// nodes 里的下标。引用时 from 引用了 to
        public var from: Int, to: Int
        public var kind: Kind
        /// 0…1
        public var weight: Double
        /// 共同作者的名字
        public var names: [String] = []
    }

    public var nodes: [String] = []
    public var edges: [Edge] = []
    /// 被库里多少篇引用
    public var citedBy: [Int] = []

    public init() {}

    public init(_ papers: [Paper], references: [String: Set<String>]) {
        nodes = papers.map(\.id)
        citedBy = Array(repeating: 0, count: papers.count)
        let at = Dictionary(nodes.enumerated().map { ($1, $0) }, uniquingKeysWith: { a, _ in a })
        var linked = Set<SIMD2<Int>>()
        func pair(_ a: Int, _ b: Int) -> SIMD2<Int> { SIMD2(min(a, b), max(a, b)) }
        for (i, id) in nodes.enumerated() {
            for t in (references[id] ?? []).sorted() {
                guard let j = at[t], j != i else { continue }
                edges.append(Edge(from: i, to: j, kind: .cites, weight: 1))
                citedBy[j] += 1
                linked.insert(pair(i, j))
            }
        }
        for (i, j, names) in Self.strongest(Self.coauthors(papers).filter { !linked.contains(pair($0.0, $0.1)) }) {
            edges.append(Edge(from: i, to: j, kind: .coauthor, weight: min(1, 0.35 + 0.15 * Double(names.count)), names: names))
            linked.insert(pair(i, j))
        }
        for (i, j, s) in TextSimilarity.neighbors(papers.map { (title: $0.title, body: $0.abstract) }) where !linked.contains(pair(i, j)) {
            edges.append(Edge(from: i, to: j, kind: .similar, weight: s))
            linked.insert(pair(i, j))
        }
    }

    /// 同一个团队的论文两两相连会织成一团：每篇只留共同作者最多的几条
    static func strongest(_ all: [(Int, Int, [String])], top: Int = 4) -> [(Int, Int, [String])] {
        var at: [Int: [Int]] = [:]
        for (k, e) in all.enumerated() { at[e.0, default: []].append(k); at[e.1, default: []].append(k) }
        var keep = Set<Int>()
        for list in at.values { keep.formUnion(list.sorted { (all[$0].2.count, -$0) > (all[$1].2.count, -$1) }.prefix(top)) }
        return keep.sorted().map { all[$0] }
    }

    /// 两位以上相同的作者；只有一位相同时，这个人要是其中一篇的第一或最后作者（避免重名）
    static func coauthors(_ papers: [Paper]) -> [(Int, Int, [String])] {
        var by: [String: [Int]] = [:]
        let keys = papers.map { p in p.authors.map { PDFAligner.normalize($0) } }
        for (i, list) in keys.enumerated() { for k in Set(list) where k.count >= 5 { by[k, default: []].append(i) } }
        var shared: [SIMD2<Int>: [String]] = [:]
        // 出现在太多论文里的名字多半是重名，或者把所有点连成一团
        for (k, list) in by where list.count >= 2 && list.count <= max(12, papers.count / 6) {
            for a in 0..<list.count { for b in (a + 1)..<list.count { shared[SIMD2(list[a], list[b]), default: []].append(k) } }
        }
        return shared.compactMap { p, names in
            let ends = [keys[p.x].first, keys[p.x].last, keys[p.y].first, keys[p.y].last]
            guard names.count >= 2 || ends.contains(names[0]) else { return nil }
            let shown = papers[p.x].authors.filter { names.contains(PDFAligner.normalize($0)) }
            return (p.x, p.y, shown)
        }.sorted { ($0.0, $0.1) < ($1.0, $1.1) }
    }

    /// 连线太多时平时先画哪些：每篇论文轮流挑自己最要紧的一条，直到够数。没超过就全画
    public func principal(_ budget: Int) -> Set<Int> {
        guard edges.count > budget else { return Set(edges.indices) }
        var own = [[[Int]]](repeating: [[], [], []], count: nodes.count)
        for (k, e) in edges.enumerated() {
            own[e.from][e.kind.rawValue].append(k)
            // 引用算在引用别人的那篇名下，另外两种没有方向
            if e.kind != .cites { own[e.to][e.kind.rawValue].append(k) }
        }
        let lists = own.map { kinds -> [Int] in
            let c = kinds[2].sorted { (citedBy[edges[$0].to], -$0) > (citedBy[edges[$1].to], -$1) }
            let a = kinds[1].sorted { (edges[$0].weight, -$0) > (edges[$1].weight, -$1) }, s = kinds[0].sorted { (edges[$0].weight, -$0) > (edges[$1].weight, -$1) }
            return (0..<max(c.count, a.count, s.count)).flatMap { r in [c, a, s].compactMap { $0.indices.contains(r) ? $0[r] : nil } }
        }
        var out = Set<Int>()
        for r in 0..<(lists.map(\.count).max() ?? 0) {
            for l in lists where r < l.count {
                out.insert(l[r])
                if out.count >= budget { return out }
            }
        }
        return out
    }

    public func neighbors(_ i: Int) -> [(node: Int, edge: Edge)] {
        edges.compactMap { $0.from == i ? ($0.to, $0) : $0.to == i ? ($0.from, $0) : nil }
    }
}

/// 标题和摘要的用词有多像（TF-IDF 余弦）。全在本机计算
public enum TextSimilarity {
    /// 每篇最像的两篇，太不像的不算。i < j，分数 0…1
    public static func neighbors(_ docs: [(title: String, body: String)], top: Int = 2, floor: Double = 0.13) -> [(Int, Int, Double)] {
        guard docs.count > 2 else { return [] }
        var counts: [[String: Double]] = docs.map { d in
            var c: [String: Double] = [:]
            for w in words(d.title) { c[w, default: 0] += 3 }
            for w in words(d.body) { c[w, default: 0] += 1 }
            return c
        }
        var df: [String: Double] = [:]
        for c in counts { for w in c.keys { df[w, default: 0] += 1 } }
        let n = Double(docs.count)
        // 只在一篇里出现的词帮不上忙
        for i in counts.indices {
            var sum = 0.0
            for (w, f) in counts[i] {
                guard df[w]! > 1 else { counts[i][w] = nil; continue }
                let v = (1 + log(f)) * log(1 + n / df[w]!)
                counts[i][w] = v
                sum += v * v
            }
            let k = sum > 0 ? 1 / sum.squareRoot() : 0
            for w in counts[i].keys { counts[i][w]! *= k }
        }
        var postings: [String: [(Int, Double)]] = [:]
        for (i, c) in counts.enumerated() { for (w, v) in c { postings[w, default: []].append((i, v)) } }
        var pairs: [SIMD2<Int>: Double] = [:]
        for i in counts.indices {
            var score = [Double](repeating: 0, count: docs.count)
            for (w, v) in counts[i] { for (j, u) in postings[w]! { score[j] += v * u } }
            let best = score.indices.filter { $0 != i && score[$0] >= floor }.sorted { (score[$0], -$0) > (score[$1], -$1) }.prefix(top)
            for j in best { pairs[SIMD2(min(i, j), max(i, j))] = min(1, score[j]) }
        }
        return pairs.map { ($0.key.x, $0.key.y, $0.value) }.sorted { ($0.0, $0.1) < ($1.0, $1.1) }
    }

    /// 英文按词（去掉复数和学术套话），中文按相邻两字
    static func words(_ s: String) -> [String] {
        var out: [String] = [], latin = "", last: Character?
        func flush() {
            defer { latin = "" }
            guard latin.count >= 3, !latin.allSatisfy(\.isNumber), !common.contains(latin) else { return }
            if latin.count > 4, latin.hasSuffix("s"), !latin.hasSuffix("ss") { latin.removeLast() }
            if !common.contains(latin) { out.append(latin) }
        }
        for c in s.lowercased() {
            if c.isASCII, c.isLetter || c.isNumber { latin.append(c); last = nil; continue }
            flush()
            if let v = c.unicodeScalars.first?.value, (0x4E00...0x9FFF).contains(v) {
                if let l = last { out.append(String([l, c])) }
                last = c
            } else { last = nil }
        }
        flush()
        return out
    }

    private static let common: Set<String> = Set("""
    the and for with that this from are our can which have has been these their its such than more most other into while also both over via per not but all any each between across under
    using use used uses new novel propose proposed proposes present presented presents paper work show shows shown demonstrate demonstrates introduce introduces introduced method methods approach approaches
    model models learning learn learned result results performance state art based task tasks data dataset datasets large training trained train significantly existing recent however further
    enable enables enabling provide provides achieve achieves achieving improve improves improved improving outperform outperforms different various multiple single two three one first second
    framework system systems problem problems high low better best without through when where they them then thus only well many how what why who will may might must should could would
    include including includes compared comparison evaluate evaluation evaluated experiment experiments extensive real world code available open source project page github http https www com
    general information approximately number order time step steps often simple effective efficient efficiently effectively key challenge challenges challenging address addresses addressing set make makes
    allow allows allowing capable capability capabilities several strong here there about after before during within among against towards toward require requires required requiring
    study studies analysis analyze find finding findings human level important design designed specifically conduct demonstrating leading remains remain despite still even
    """.split(whereSeparator: \.isWhitespace).map(String.init))
}
