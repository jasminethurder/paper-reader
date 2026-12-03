import Foundation
import Testing
@testable import PaperCore

@Suite("论文之间的联系")
struct CitationGraphTests {
    private func paper(_ id: String, _ title: String, authors: [String] = [], abstract: String = "") -> Paper {
        var p = Paper(id: "arxiv-" + id, origin: .arxiv, title: title)
        p.arxivId = id
        p.authors = authors
        p.abstract = abstract
        return p
    }

    @Test("从参考文献认出 arXiv 编号，不被 DOI 骗到")
    func ids() {
        let d = ReferenceDigest(#"""
        arXiv preprint arXiv:2406.09246v3, 2024. \url{https://arxiv.org/abs/1706.03762}. doi:10.1109/CVPR.2019.00123.
        10.1109/ICRA48891.2023.10160591. \eprint{hep-th/9901001}. pp. 1234.5678--90. 10.48550/arXiv.2303.04137
        """#)
        #expect(d.arxivIds == ["2406.09246", "1706.03762", "hep-th/9901001", "2303.04137"])
    }

    @Test("按标题找：忽略大小写、断行、LaTeX 命令；太短的标题不算")
    func titles() {
        let a = paper("1706.03762", "Attention Is All You Need"), b = paper("2410.24164", "$π_0$: A Vision-Language-Action Flow Model for General Robot Control")
        let c = paper("1912.00001", "Dota 2"), d = paper("2301.00001", "Something Entirely Unrelated to the Others")
        let index = TitleIndex([a, b, c, d])
        let tex = ReferenceDigest(#"\bibitem{v} A.~Vaswani. \newblock \emph{Attention is all you {N}eed}. In NIPS. \bibitem{p} K. Black. \newblock {$\pi_0$}: A vision-language-action flow model for general robot control. Dota 2."#)
        #expect(index.matches(tex, excluding: "x") == [a.id, b.id])
        #expect(index.matches(tex, excluding: a.id) == [b.id])
        let pdf = ReferenceDigest("[1] Vaswani, A. et al.: Atten-\ntion is all you\nneed (2017)")
        #expect(index.matches(pdf, excluding: "x") == [a.id])
        // 有编号时不看标题
        #expect(index.matches(ReferenceDigest("arXiv:2301.00001"), excluding: "x") == [d.id])
        #expect(index.matches(ReferenceDigest(""), excluding: "x").isEmpty)
    }

    @Test(".bib 只取正文引用了的条目")
    func bib() {
        let bib = "@article{a1, title={One}}\n@inproceedings{b2, title={Two}}\n@misc{c3,\n title={Three}}"
        let used = ReferenceText.cited(#"As in \citep[see][]{a1, c3} and \textbf{b2}."#, in: bib)
        #expect(used.contains("One") && used.contains("Three") && !used.contains("Two"))
        #expect(ReferenceText.cited(#"\nocite{*}"#, in: bib) == bib)
    }

    @Test("源码里的 .bbl 优先，摘要有缓存，文件变了会重新提取")
    func files() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("graph-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let files = PaperFiles(dir: dir), cache = dir.appendingPathComponent("cache")
        #expect(ReferenceText.digest("p", files: files, cache: cache) == nil)
        try FileManager.default.createDirectory(at: files.sourceDir, withIntermediateDirectories: true)
        let filler = String(repeating: "\\bibitem{x} Someone. Some title here. 2020.\n", count: 8)
        try TextFile.write(filler + "arXiv:2406.09246", to: files.sourceDir.appendingPathComponent("main.bbl"))
        try TextFile.write("@misc{k, eprint={1706.03762}}", to: files.sourceDir.appendingPathComponent("refs.bib"))
        // 修改时间只精确到秒：直接改一下，表示文件变了
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -50)], ofItemAtPath: files.sourceDir.path)
        let first = try #require(ReferenceText.digest("p", files: files, cache: cache))
        #expect(first.arxivIds == ["2406.09246"])
        #expect(ReferenceText.digest("p", files: files, cache: cache) == first)
        try TextFile.write(filler + "arXiv:2303.04137", to: files.sourceDir.appendingPathComponent("main.bbl"))
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -5)], ofItemAtPath: files.sourceDir.path)
        #expect(ReferenceText.digest("p", files: files, cache: cache)?.arxivIds == ["2303.04137"])
    }

    @Test("共同作者：两位以上，或有一位是第一 / 最后作者；重名不算")
    func authors() {
        let a = paper("1", "A", authors: ["Alice Zhang", "Bob Stone", "Wei Wang", "Carol King"])
        let b = paper("2", "B", authors: ["Dave Hill", "Bob Stone", "Wei Wang", "Erin Moss"])
        let c = paper("3", "C", authors: ["Frank Lake", "Wei Wang", "Gina Park"])
        let d = paper("4", "D", authors: ["Carol King", "Hugo West"])
        let g = PaperGraph([a, b, c, d], references: [:])
        func has(_ i: Int, _ j: Int) -> Bool { g.edges.contains { $0.kind == .coauthor && ($0.from, $0.to) == (i, j) } }
        #expect(has(0, 1) && has(0, 3) && !has(0, 2) && !has(1, 2) && !has(2, 3))
        #expect(g.edges.first { $0.from == 0 && $0.to == 1 }?.names == ["Bob Stone", "Wei Wang"])
    }

    @Test("同一团队的论文很多时，每篇只留几条最强的共同作者连线")
    func crowd() {
        let team = ["Alice Zhang", "Bob Stone", "Erin Moss", "Frank Lake"]
        let papers = (0..<30).map { paper("\($0)", "P\($0)", authors: $0 < 2 ? team : Array(team.prefix(2))) }
        let all = (0..<30).flatMap { a in ((a + 1)..<30).map { b in (a, b, papers[a].authors.filter(papers[b].authors.contains)) } }
        let kept = PaperGraph.strongest(all)
        #expect(all.count == 435 && kept.count <= 120)
        #expect(kept.contains { $0.0 == 0 && $0.1 == 1 })
        #expect((0..<30).allSatisfy { i in kept.contains { $0.0 == i || $0.1 == i } })
    }

    @Test("连线太多时只挑主要的，每篇论文都还留着联系")
    func principal() {
        let papers = (0..<40).map { paper("\($0)", "P\($0)") }
        let refs = Dictionary(uniqueKeysWithValues: (1..<40).map { i in (papers[i].id, Set((0..<i).map { papers[$0].id })) })
        let g = PaperGraph(papers, references: refs), cites = g.edges.filter { $0.kind == .cites }.count
        #expect(cites == 780 && g.principal(2000).count == g.edges.count)
        let kept = g.principal(60)
        #expect(kept.count == 60)
        #expect((0..<40).allSatisfy { i in kept.contains { g.edges[$0].from == i || g.edges[$0].to == i } })
        // 先留指向被引最多的那篇的
        #expect((1..<40).allSatisfy { i in kept.contains { g.edges[$0].from == i && g.edges[$0].to == 0 } })
    }

    @Test("引用优先于其他联系，被引次数只算库里的")
    func kinds() {
        let a = paper("2001.00001", "Alpha", authors: ["Alice Zhang", "Bob Stone"]), b = paper("2002.00002", "Beta", authors: ["Alice Zhang", "Bob Stone"])
        let g = PaperGraph([a, b], references: [b.id: [a.id, "不在库里"]])
        #expect(g.edges == [PaperGraph.Edge(from: 1, to: 0, kind: .cites, weight: 1)])
        #expect(g.citedBy == [1, 0])
        #expect(g.neighbors(0).map(\.node) == [1])
    }

    @Test("用词相近：同一话题连在一起，不同话题不连")
    func similar() {
        let robots = ["Dexterous robot manipulation with tactile grasping policies", "Tactile grasping for dexterous robot hands", "Robot hand grasping and tactile manipulation"]
        let text = ["Parsing syntax trees of morphologically rich sentences", "Syntax parsing with treebank sentences", "Morphology and syntax in treebank parsing"]
        let n = TextSimilarity.neighbors((robots + text).map { (title: $0, body: $0) })
        #expect(!n.isEmpty && n.allSatisfy { ($0.0 < 3) == ($0.1 < 3) && $0.0 < $0.1 && $0.2 <= 1 })
        #expect(TextSimilarity.words("机器人学习 models of robots") == ["机器", "器人", "人学", "学习", "robot"])
    }

    @Test("布局：结果固定，点不重叠，同组更近")
    func layout() {
        let papers = (0..<24).map { paper("24\(String(format: "%02d", $0 % 12 + 1)).0\(1000 + $0)", "Paper \($0)") }
        let refs = Dictionary(uniqueKeysWithValues: (1..<24).map { (papers[$0].id, Set([papers[$0 % 5].id])) })
        let g = PaperGraph(papers, references: refs), clusters = papers.indices.map { Optional(String($0 % 3)) }, radii = papers.map { _ in 6.0 }
        var one = StarLayout(g, clusters: clusters, radii: radii), two = one
        one.settle()
        two.settle()
        #expect(one.positions == two.positions && one.heat == 0)
        #expect(one.positions.allSatisfy { $0.x.isFinite && $0.y.isFinite })
        func dist(_ i: Int, _ j: Int) -> Double { let d = one.positions[i] - one.positions[j]; return (d.x * d.x + d.y * d.y).squareRoot() }
        var closest = Double.infinity, inside: [Double] = [], across: [Double] = []
        for i in papers.indices { for j in papers.indices where j > i {
            closest = min(closest, dist(i, j))
            if clusters[i] == clusters[j] { inside.append(dist(i, j)) } else { across.append(dist(i, j)) }
        } }
        #expect(closest > 16)
        #expect(inside.reduce(0, +) / Double(inside.count) < across.reduce(0, +) / Double(across.count) * 0.8)
        // 空图、只有一篇
        var none = StarLayout(PaperGraph(), clusters: [], radii: [])
        none.settle()
        #expect(none.positions.isEmpty)
    }

    /// 星座名不压着星和别的名字，也不跑到画面外面
    @Test func titlesKeepClear() {
        let view = CGRect(x: 0, y: 0, width: 690, height: 750)
        // 三组星挤在中间，第四组只有一颗，第五组没有星
        var stars: [StarTitles.Star] = []
        for i in 0..<24 {
            let a = Double(i) * 2.399963, r = 26 * Double(i + 1).squareRoot()
            stars.append(.init(at: CGPoint(x: 345 + cos(a) * r, y: 375 + sin(a) * r), radius: 12, label: CGSize(width: 40, height: 14), group: i % 3))
        }
        stars.append(.init(at: CGPoint(x: 680, y: 20), radius: 8, label: .zero, group: 3))
        let sizes = [CGSize(width: 130, height: 26), CGSize(width: 70, height: 26), CGSize(width: 90, height: 26), CGSize(width: 110, height: 26), CGSize(width: 50, height: 26)]
        let legend = CGRect(x: 290, y: 696, width: 400, height: 54)
        let found = StarTitles.places(stars, sizes: sizes, in: view, avoid: [legend])
        #expect(found.count == 5 && found[4] == nil)
        let boxes = zip(found, sizes).compactMap { p, s in p.map { CGRect(x: $0.x - s.width / 2, y: $0.y - s.height / 2, width: s.width, height: s.height) } }
        #expect(boxes.count == 4)
        for (i, b) in boxes.enumerated() {
            #expect(view.contains(b) && !b.intersects(legend))
            #expect(!boxes.indices.contains { $0 != i && boxes[$0].intersects(b) })
            #expect(!stars.contains { hypot($0.at.x - min(max($0.at.x, b.minX), b.maxX), $0.at.y - min(max($0.at.y, b.minY), b.maxY)) < $0.radius })
        }
        #expect(found == StarTitles.places(stars, sizes: sizes, in: view, avoid: [legend]))
        #expect(StarTitles.places([], sizes: [], in: view).isEmpty)
    }
}
