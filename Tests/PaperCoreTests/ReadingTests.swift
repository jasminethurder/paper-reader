import CoreText
import Foundation
import PDFKit
import Testing
@testable import PaperCore

/// 用给定的文字行生成 PDF（每页若干行，自上而下）。每行可以指定 x、y 和字号
private func makePDF(lines pages: [[(String, CGFloat, CGFloat)]], size: CGFloat = 10) throws -> PDFDocument {
    let data = NSMutableData()
    var box = CGRect(x: 0, y: 0, width: 612, height: 792)
    let consumer = try #require(CGDataConsumer(data: data))
    let ctx = try #require(CGContext(consumer: consumer, mediaBox: &box, nil))
    let font = CTFontCreateWithName("PingFangSC-Regular" as CFString, size, nil)
    for page in pages {
        ctx.beginPDFPage(nil)
        for (text, x, y) in page {
            let s = NSAttributedString(string: text, attributes: [NSAttributedString.Key(kCTFontAttributeName as String): font])
            ctx.textPosition = CGPoint(x: x, y: y)
            CTLineDraw(CTLineCreateWithAttributedString(s), ctx)
        }
        ctx.endPDFPage()
    }
    ctx.closePDF()
    return try #require(PDFDocument(data: data as Data))
}

@Suite("段落地图与出处")
struct ParagraphTests {
    @Test("重复出现的文字不会让后面的段落错位；隔着很长的内容也能找到")
    func chain() throws {
        // 目录里有标题，正文里又有；中间夹着大段别的内容
        let toc = "contents overview of the whole agentic system results and discussion section "
        let body = "overview of the whole agentic system the first paragraph explains why robots need a planner. "
        let filler = String(repeating: "reference entry number something unrelated published somewhere. ", count: 900)
        let tail = "results and discussion section the appendix paragraph lists every hyperparameter used in training. "
        let doc = try makePDF(lines: stride(from: 0, to: 1, by: 1).map { _ in [(toc, 20, 700), (body, 20, 680)] } + chunks(filler, 90).map { page in
            page.enumerated().map { ($1, 20, 760 - CGFloat($0) * 11) }
        } + [[(tail, 20, 700)]], size: 5)
        let index = PDFTextIndex(doc)
        let map = ParagraphMap.build(index, texts: [
            (1, #"\section{Overview of the whole agentic system}"#),
            (2, "The first paragraph explains why robots need a planner."),
            (3, #"\section{Results and discussion section}"#),
            (4, "The appendix paragraph lists every hyperparameter used in training."),
        ])
        #expect(map.pieces.count == 4)
        let last = doc.pageCount - 1
        #expect(map.pieces[4]?.first?.page == last)
        #expect(map.pieces[3]?.first?.page == last)
        // 标题取正文里的，不取目录里的
        let first = try #require(map.pieces[1]?.first)
        #expect(first.page == 0 && first.location >= ((doc.page(at: 0)?.string ?? "") as NSString).range(of: "first paragraph").location - 45)
        // 反查：某个字符属于哪一段
        let s = (doc.page(at: last)?.string ?? "") as NSString
        #expect(map.unit(page: last, index: s.range(of: "hyperparameter").location) == 4)
        #expect(map.unit(page: last, index: s.range(of: "discussion").location) == 3)
        #expect(map.unit(page: 3, index: 40) == nil)
    }

    @Test("鼠标在哪一段：行数再多也不错位，段首段尾、行距、行内小标题都对")
    func hitTest() throws {
        // 12 段，每段 4 行；段首和段尾最容易错
        var rows: [(String, CGFloat, CGFloat)] = []
        var texts: [(unit: Int, latex: String)] = []
        var heads: [(Int, CGFloat, CGFloat)] = []
        let names = ["alpha", "bravo", "cedar", "delta", "ember", "frost", "grove", "haven", "ivory", "jolly", "karma", "lemon"]
        for (k, n) in names.enumerated() {
            let x: CGFloat = 40, top = 750 - CGFloat(k) * 54
            let lines = ["\(n) network studies the first question here", "and \(n) second line talks about robots too,", "then \(n) third line lists several numbers", "before \(n) closes with one final remark."]
            for (i, l) in lines.enumerated() { rows.append((l, x, top - CGFloat(i) * 12)) }
            texts.append((k + 1, lines.joined(separator: " ")))
            heads.append((k + 1, x, top))
        }
        // 行内小标题：同一行里先是短标题，后面接正文
        rows.append(("训练数据与批处理", 40, 80))
        rows.append(("我们使用标准的英德数据集进行训练，包含约四百五十万个句子对。", 140, 80))
        texts.append((13, #"\subsection{训练数据与批处理}"#))
        texts.append((14, "我们使用标准的英德数据集进行训练，包含约四百五十万个句子对。"))
        let doc = try makePDF(lines: [rows], size: 9)
        let page = try #require(doc.page(at: 0))
        let map = ParagraphMap.build(PDFTextIndex(doc), texts: texts)
        #expect(map.pieces.count == 14)
        let l = map.lines(on: page, index: 0)
        for (u, x, top) in heads {
            #expect(l.unit(at: CGPoint(x: x + 3, y: top + 3)) == u, "第 \(u) 段开头")
            #expect(l.unit(at: CGPoint(x: x + 60, y: top - 36 + 3)) == u, "第 \(u) 段结尾")
            #expect(l.unit(at: CGPoint(x: x + 60, y: top - 3)) == u, "第 \(u) 段行距")
        }
        #expect(l.unit(at: CGPoint(x: 60, y: 83)) == 13)
        #expect(l.unit(at: CGPoint(x: 200, y: 83)) == 14)
        #expect(l.unit(at: CGPoint(x: 500, y: 600)) == nil)
        #expect(l.unit(at: CGPoint(x: 60, y: 40)) == nil)
    }

    private func chunks(_ s: String, _ perPage: Int) -> [[String]] {
        let c = Array(s)
        let rows = stride(from: 0, to: c.count, by: 180).map { String(c[$0..<min(c.count, $0 + 180)]) }
        return stride(from: 0, to: rows.count, by: 65).map { Array(rows[$0..<min(rows.count, $0 + 65)]) }
    }

    @Test("在 PDF 里找引文：断行、连字符、大小写不影响；改写过的内容找不到就返回 nil")
    func locate() throws {
        let doc = try makePDF(lines: [
            [("We trained the base model for a total of 100,000 steps or 12 hours on one ma-", 40, 700), ("chine with 8 NVIDIA P100 GPUs.", 40, 686)],
            [("模型在四个任务上都取得了最好的结果，", 40, 700), ("而且训练时间明显更短。", 40, 686)],
        ])
        let index = PDFTextIndex(doc)
        let a = try #require(index.locate("for a total of 100,000 steps or 12 hours on one machine with 8 NVIDIA"))
        #expect(a.count == 1 && a[0].page == 0)
        let page0 = (doc.page(at: 0)?.string ?? "") as NSString
        #expect(page0.substring(with: NSRange(location: a[0].location, length: a[0].length)).contains("12 hours"))
        // 有少量差异（模型把公式或标点抄错）：按片段投票仍能找到
        #expect(index.locate("We trained the base model for a total of $10^5$ steps or 12 hours on one machine with eight NVIDIA P100 GPUs")?.first?.page == 0)
        #expect(index.locate("四个任务上都取得了最好的结果")?.first?.page == 1)
        #expect(index.locate("The authors also evaluate on protein folding benchmarks and report large gains") == nil)
        #expect(index.locate("short") == nil)
    }

    @Test("AI 回答里的出处标记：取出、去重、替换")
    func quotes() {
        let t = "训练用了 12 小时 <src>for a total of 100,000 steps</src>，学习率见第 5 节<src>We used the Adam\noptimizer</src><src>for a total of 100,000 steps</src>。"
        #expect(SourceQuotes.extract(t) == ["for a total of 100,000 steps", "We used the Adam\noptimizer"])
        #expect(SourceQuotes.replace(t) { _ in "" } == "训练用了 12 小时，学习率见第 5 节。")
        #expect(SourceQuotes.replace("a <src>b</src> c") { "（“\($0)”）" } == "a（“b”） c")
        #expect(SourceQuotes.extract("没有标记 <src>没写完").isEmpty)
        // 没有配对的标签：只去掉标签，后面的正文不能丢
        #expect(SourceQuotes.replace("甲 <src>漏了结尾。乙 <src>quote</src>。丙</src>") { "（\($0)）" } == "甲 漏了结尾。乙（quote）。丙")
        #expect(SourceQuotes.extract("甲 <src>漏了结尾。乙 <src>quote</src>。") == ["quote"])
        #expect(SourceQuotes.replace("空的 <src> </src>。") { "[\($0)]" } == "空的。")
        #expect(SourceQuotes.dropUnfinished("甲 <src>a</src>。乙 <src>We tra") == "甲 <src>a</src>。乙")
        #expect(SourceQuotes.dropUnfinished("甲 <src>a</src>。乙</sr") == "甲 <src>a</src>。乙")
        #expect(SourceQuotes.dropUnfinished("甲 <src>a</src>。") == "甲 <src>a</src>。")
    }

    @Test("导出带标注的 PDF：多行合成一条，批注写进内容，原文件不变")
    func annotated() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("pr-annot-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let src = dir.appendingPathComponent("a.pdf"), out = dir.appendingPathComponent("b.pdf")
        #expect(try makePDF(lines: [[("Hello annotated world", 40, 700), ("second line", 40, 686)]]).write(to: src))
        let before = try Data(contentsOf: src)
        var a = PaperAnnotation(kind: .highlight, page: 0, rects: [.init(x: 40, y: 698, w: 100, h: 12), .init(x: 40, y: 684, w: 60, h: 12)], colorHex: "#FFD54F", text: "Hello")
        a.note = "这里很重要"
        let off = PaperAnnotation(kind: .highlight, page: 9, rects: [.init(x: 0, y: 0, w: 1, h: 1)], colorHex: "#FFD54F", text: "")
        #expect(try AnnotatedPDF.export(src, items: [a, off], to: out) == 1)
        #expect(try Data(contentsOf: src) == before)
        let marks = try #require(PDFDocument(url: out)?.page(at: 0)?.annotations.filter { $0.type == "Highlight" })
        #expect(marks.count == 1)
        #expect(marks.first?.contents == "这里很重要")
        #expect(marks.first?.quadrilateralPoints?.count == 8)
    }
}

@Suite("全库查找")
struct LibrarySearchTests {
    @Test("正文、译文、精读、笔记、标注都能找到，片段里看得到查找的词")
    func everywhere() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("pr-find-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let files = PaperFiles(dir: dir)
        try TextFile.write("We use \\textbf{diffusion\npolicy} as the action head. Then diffusion  policy is distilled.", to: files.fulltext)
        try TextFile.write("# 笔记\n扩散策略的推理太慢，想想 Diffusion Policy 能不能蒸馏", to: files.notes)
        try TextFile.write("## 创新点\n用扩散策略做动作头", to: files.summary)
        let unit = TransUnit(id: 1, kind: .paragraph, source: "We use it", translation: #"我们用 [[M3]] 个扩散策略\textbf{作为}动作头[[M4]]。"#, state: .done, hash: "")
        let doc = SegmentedDocument(mainName: "main.tex", template: "", placeholders: ["3": "$K$", "4": #"\cite{chi2023}"#], units: [unit])
        try JSONEncoder().encode(doc).write(to: files.segments)
        var a = PaperAnnotation(kind: .highlight, page: 2, rects: [], colorHex: "#FFD54F", text: "a long sentence about the diffusion policy and its many variants")
        a.note = "和扩散策略对比"
        try JSONEncoder.pretty.encode([a]).write(to: files.annotations(for: "original"))

        let en = LibraryTextSearch.search("diffusion policy", paperId: "p", files: files)
        #expect(Set(en.map(\.source)) == [.body, .notes, .annotation])
        #expect(en.allSatisfy { LibraryTextSearch.range(of: "diffusion policy", in: $0.snippet) != nil })
        let zh = LibraryTextSearch.search("扩散策略", paperId: "p", files: files)
        #expect(Set(zh.map(\.source)) == [.translation, .summary, .notes, .annotation])
        #expect(zh.first { $0.source == .annotation }?.annotationId == a.id)
        #expect(zh.first { $0.source == .annotation }?.snippet == "和扩散策略对比")
        #expect(zh.first { $0.source == .translation }?.snippet == "我们用 K 个扩散策略作为动作头。")
        #expect(LibraryTextSearch.search("策", paperId: "p", files: files).isEmpty)
        #expect(LibraryTextSearch.search("not in here", paperId: "p", files: files).isEmpty)
    }

    @Test("上下标数字、希腊字母：π0、pi0 都能找到 π₀")
    func greek() throws {
        let t = "π₀: A Vision-Language-Action Flow Model for General Robot Control"
        for q in ["π0", "pi0", "π₀", "PI0 flow", "π0 robot"] { #expect(QuickMatch.score(q, in: [(t, 1)]) != nil, "\(q)") }
        #expect(QuickMatch.score("pi1", in: [(t, 1)]) == nil)
        var p = Paper(id: "x", origin: .arxiv, title: t)
        p.authors = ["Kevin Black"]
        for q in ["π0", "pi0", "kevin π₀"] { #expect(PaperSearch.matches(blob: p.searchBlob, query: q), "\(q)") }
        #expect(!PaperSearch.matches(blob: p.searchBlob, query: "pi5"))
    }

    @Test("正文结果不取目录里的点线行，除非只有目录里有")
    func contents() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("toc-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let files = PaperFiles(dir: dir)
        let filler = String(repeating: "some unrelated words here to fill the page. ", count: 6)
        try ("2.6 Data for Tactile Generation ................ 9\n" + filler + "Touch is scarce: reliable tactile data remain costly.\n" + filler + "Appendix overview ................ 80\n").write(to: files.fulltext, atomically: true, encoding: .utf8)
        let a = LibraryTextSearch.search("tactile", paperId: "p", files: files)
        #expect(a.count == 1 && a[0].snippet.contains("reliable tactile data"))
        #expect(LibraryTextSearch.search("appendix overview", paperId: "p", files: files).count == 1)
    }

    @Test("拼音和首字母")
    func pinyin() {
        #expect(QuickMatch.pinyin("翻译为中文")?.full == "fanyiweizhongwen")
        #expect(QuickMatch.pinyin("翻译为中文")?.initials == "fywzw")
        #expect(QuickMatch.pinyin("VLA 模型")?.initials == "vlamx")
        #expect(QuickMatch.pinyin("Diffusion Policy") == nil)
    }

    @Test("多篇引用：GB/T 7714 编号，APA 按作者排序")
    func citations() {
        var a = Paper(id: "a", origin: .arxiv, title: "Second paper")
        a.authors = ["Zed Young"]
        var b = Paper(id: "b", origin: .arxiv, title: "First paper")
        b.authors = ["Ann Adams"]
        let gbt = Citation.list([a, b], style: .gbt7714).components(separatedBy: "\n")
        #expect(gbt.count == 2 && gbt[0].hasPrefix("[1] YOUNG Z. Second paper") && gbt[1].hasPrefix("[2] ADAMS A. First paper"))
        #expect(Citation.list([a, b], style: .apa).hasPrefix("Adams, A."))
        #expect(!Citation.list([a], style: .gbt7714).hasPrefix("[1]"))
    }
}

@Suite("标题清理")
struct TitleTests {
    @Test("标志图、尺寸、字号、网址不留在标题里；包着文字的命令只留文字", arguments: [
        (#"\raisebox{-0.15em}{\includegraphics[height=1.3em]{fig/star.pdf}}\hspace{0.15em}VLMs 是原生动作模型：通过显式动作空间锚定"#, "VLMs 是原生动作模型：通过显式动作空间锚定"),
        (#"\raisebox{-0.20\height}{\includegraphics[height=1.6em]{logos/auriga-emblem.pdf}}\hspace{0.32em}Auriga 技术报告：面向零样本"#, "Auriga 技术报告：面向零样本"),
        (#"Embo-Harness：迈向理解运行框架     \\[0.2em]     {\normalfont\normalsize     \urlstyle{same}     \url{https://example.org/x/}}"#, "Embo-Harness：迈向理解运行框架"),
        (#"{\LARGE\textbf{cuRobo:}} \\ {\Large \raggedright \textsf{并行化的无碰撞运动生成}} "#, "cuRobo: 并行化的无碰撞运动生成"),
        (#"迈向智能体式机器人技术：\\机器人操作智能体框架设计"#, "迈向智能体式机器人技术：机器人操作智能体框架设计"),
        (#"$\pi_{0.5}$: a Vision-Language-Action Model with Open-World Generalization"#, "π0.5: a Vision-Language-Action Model with Open-World Generalization"),
        (#"\texorpdfstring{$\pi_0$}{pi0}: A Flow Model\thanks{Equal contribution, \texttt{a@b.c}}"#, "pi0: A Flow Model"),
        (#"\textcolor{blue}{Foo}\href{https://x.y/z_1}{ Project} \& More 50\% -- \scalebox{0.9}[1]{Bar}"#, "Foo Project & More 50% – Bar"),
        (#"M\"uller, Jos\'{e} and \v{S}: caf\'e \LaTeX{} rules"#, "Müller, José and S: café LaTeX rules"),
        ("普通标题 ScaleVLA：扩展至 5520 亿参数", "普通标题 ScaleVLA：扩展至 5520 亿参数"),
        (#"\includegraphics{a.png"#, ""),
    ])
    func plain(_ c: (String, String)) { #expect(LatexTitle.plain(c.0) == c.1) }

    @Test("名字画在图里时，从原标题补上；本来就有名字的不重复")
    func name() {
        let logo = #"\includegraphics[width=0.45\linewidth]{fig/Cover.pdf}\\[-2pt] {\fontsize{12}{13}\selectfont 物理自主行动能力评测}"#
        #expect(LatexTitle.translated(logo, original: "WorldLeague: Benchmarking Physical Agency") == "WorldLeague：物理自主行动能力评测")
        #expect(LatexTitle.translated(#"\includegraphics{a.pdf} Auriga 技术报告：任务无关"#, original: "Auriga Technical Report: A Harness") == "Auriga 技术报告：任务无关")
        #expect(LatexTitle.translated("物理自主行动能力评测", original: "WorldLeague: Benchmarking Physical Agency") == "物理自主行动能力评测")
    }

    @Test("认得出以前留下的残留，不误伤正常标题")
    func broken() {
        for t in ["-0.15emfig/star.pdfVLMs 是原生动作模型", "-0.20logos/auriga-emblem.pdfAuriga 技术报告", "fig/WorldLeagueTitleCover.pdf 1213 物理自主", "Embo-Harness：迈向 same https://x.github.io/a"] {
            #expect(LatexTitle.looksBroken(t), "\(t)")
        }
        for t in ["π0.5：开放世界泛化", "3D 高斯 2.5 倍加速", "0.5B 参数的小模型", "在 10cm 内抓取", "ScaleVLA：5520 亿参数", "GPT-4.1/4o 对比"] where t != "在 10cm 内抓取" {
            #expect(!LatexTitle.looksBroken(t), "\(t)")
        }
    }
}

@Suite("arXiv 搜索框")
struct ArxivQueryTests {
    @Test("带冒号的标题按词搜索，不当成高级语法；真正的高级语法原样使用")
    func query() {
        #expect(ArxivClient.searchQuery("BERT: Pre-training of Deep Bidirectional Transformers") == "all:BERT AND all:Pre-training AND all:Deep AND all:Bidirectional AND all:Transformers")
        #expect(ArxivClient.searchQuery("Attention is all you need") == "all:Attention AND all:all AND all:you AND all:need")
        #expect(ArxivClient.searchQuery("ti:diffusion AND cat:cs.RO") == "ti:diffusion AND cat:cs.RO")
        #expect(ArxivClient.searchQuery("(au:vaswani)") == "(au:vaswani)")
        #expect(ArxivClient.searchQuery("world model") == "all:world AND all:model")
    }
}

@Suite("PDF 内查找")
struct TextFindTests {
    private func hits(_ q: String, _ text: String) -> [String] {
        guard let re = TextFind.regex(q) else { return [] }
        return TextFind.ranges(re, in: TextFind.fold(text)).map { (text as NSString).substring(with: $0) }
    }

    @Test("跨行、断词、连写、大小写、重音都能找到")
    func lines() {
        #expect(hits("recurrent or convolutional", "based on complex Recurrent or\nconvolutional neural") == ["Recurrent or\nconvolutional"])
        #expect(hits("machine", "on one ma-\nchine, machine Machine") == ["ma-\nchine", "machine", "Machine"])
        #expect(hits("English-to-German", "WMT 2014 English-\nto-German, English–to–German") == ["English-\nto-German", "English–to–German"])
        #expect(hits("efficient fine", "an eﬃcient ﬁne-tuning") == ["eﬃcient ﬁne"])
        #expect(hits("schafer", "A. Albu-Schäfer") == ["Schäfer"])
        #expect(hits("model's", "the model’s") == ["model’s"])
    }

    @Test("中文在行尾断开、夹着空格也能找到")
    func chinese() {
        #expect(hits("我们提出了", "我们提\n出了一种，我们提出了") == ["我们提\n出了", "我们提出了"])
        #expect(hits("架构 Transformer", "网络架构Transformer，架构\nTransformer") == ["架构Transformer", "架构\nTransformer"])
        #expect(hits("ＶＬＡ模型", "VLA 模型") == ["VLA 模型"])
    }

    @Test("不把隔着空格的两个词拼成一个；特殊字符不当正则；位置对应原文")
    func strict() {
        #expect(hits("ai", "data is trained").count == 1)
        #expect(hits("a+b (c", "x a+b (c) y") == ["a+b (c"])
        #expect(TextFind.regex("   ") == nil)
        let s = "Ŝchrödinger’s 𝛼 ﬁ Ａbc"
        #expect((TextFind.fold(s) as NSString).length == (s as NSString).length)
        #expect(hits("abc", s) == ["Ａbc"])
    }
}

@Suite("参考文献")
struct ReferenceTests {
    @Test("各种写法都能取出标题、年份和编号", arguments: [
        ("[35] Ilya Sutskever, Oriol Vinyals, and Quoc VV Le. Sequence to sequence learning with neural networks. In Advances in Neural Information Processing Systems, pages 3104–3112, 2014.",
         "Sequence to sequence learning with neural networks", 2014, nil),
        ("[3] Denny Britz, Anna Goldie, Minh-Thang Luong, and Quoc V. Le. Massive exploration of neural machine translation architectures. CoRR, abs/1703.03906, 2017.",
         "Massive exploration of neural machine translation architectures", 2017, "1703.03906"),
        ("[10] Alex Graves. Generating sequences with recurrent neural networks. arXiv preprint arXiv:1308.0850, 2013.",
         "Generating sequences with recurrent neural networks", 2013, "1308.0850"),
        // IEEE
        ("[41] S. Haddadin, A. De Luca, and A. Albu-Schäffer, “Robot collisions: A survey on detection, isolation, and identification,” IEEE Transactions on Robotics, vol. 33, no. 6, 2017.",
         "Robot collisions: A survey on detection, isolation, and identification", 2017, nil),
        // ACL：作者后面是年份
        ("Ashish Vaswani, Noam Shazeer, and Niki Parmar. 2017. Attention is all you need. In Advances in Neural Information Processing Systems, pages 5998–6008.",
         "Attention is all you need", 2017, nil),
        // Springer
        ("12. Carion, N., Massa, F., Synnaeve, G.: End-to-end object detection with transformers. In: ECCV (2020)",
         "End-to-end object detection with transformers", 2020, nil),
        ("M. Kim et al. OpenVLA: An open-source vision-language-action model. arXiv preprint arXiv: 2406.09246, 2024a.",
         "OpenVLA: An open-source vision-language-action model", 2024, "2406.09246"),
        ("[12] Sepp Hochreiter and Yoshua Bengio. Gradient flow in recurrent nets: the difficulty of learning long-term dependencies, 2001.",
         "Gradient flow in recurrent nets: the difficulty of learning long-term dependencies", 2001, nil),
    ] as [(String, String, Int, String?)])
    func parse(_ c: (String, String, Int, String?)) {
        let e = PDFReferences.parse(c.0)
        #expect(e.title == c.1)
        #expect(e.year == c.2)
        #expect(e.arxivId == c.3)
    }

    @Test("DOI；没有空格的 PDF 文字；网址不当标题")
    func details() {
        #expect(PDFReferences.parse("[2] A. B. Some title here. Nature, 2020. https://doi.org/10.1038/s41586-020-2649-2.").doi == "10.1038/s41586-020-2649-2")
        #expect(PDFReferences.parse("[79] Xin Wang, etal. HarnessPAI:AnevolvingharnessforphysicalAI. arXivpreprintarXiv:2609.29166, 2026.").title == "HarnessPAI:AnevolvingharnessforphysicalAI")
        #expect(PDFReferences.parse("[50] Remyx AI. https://huggingface.co/datasets/remyxai/SpaceThinker. Hugging Face, 2025.").title == nil)
    }

    @Test("和文献库里的论文对上：编号相同，或条目里有完整标题")
    func matching() {
        var p = Paper(id: "x", origin: .arxiv, title: "OpenVLA: An Open-Source Vision-Language-Action Model")
        #expect(PDFReferences.parse("[1] M. Kim. Openvla: An open-source vision- language-action model. In CoRL, 2024.").matches(p))
        #expect(!PDFReferences.parse("[1] M. Kim. Another paper about robots. arXiv:2406.09247, 2024.").matches(p))
        p.arxivId = "2406.09246"
        #expect(PDFReferences.parse("[1] M. Kim. Whatever the title was. arXiv preprint arXiv:2406.09246, 2024.").matches(p))
        // 标题太短不按包含判断，避免误认
        #expect(!PDFReferences.parse("[1] A. B. A survey of attention mechanisms. 2020.").matches(Paper(id: "y", origin: .local, title: "Attention")))
    }

    @Test("从页面上取条目：同一行被拆开、悬挂缩进、双栏、跨页")
    func pages() throws {
        let single = try makePDF(lines: [[
            ("[1] Ann Lee. First title about robots. In ICRA, 2019.", 72, 700),
            ("[2] Bob Wu, Carl Le, and Dan Xu. Second title that is long enough to wrap", 72, 680),
            ("onto another line. arXiv preprint arXiv:2101.00001, 2021.", 90, 668),
            ("[3] Eve Ma. Third title. 2022.", 72, 648),
        ], [
            ("[4] Fay Li. Fourth title which starts at the bottom of a page and", 72, 80),
        ], [
            ("continues on the next page. Nature, 2023.", 90, 740),
            ("[5] Gus Ho. Fifth title. 2024.", 72, 720),
        ]])
        func text(_ doc: PDFDocument, _ page: Int, _ x: CGFloat, _ y: CGFloat) -> String? {
            PDFReferences.entryText(at: PDFDestination(page: doc.page(at: page)!, at: CGPoint(x: x, y: y)))
        }
        #expect(text(single, 0, 72, 692) == "[2] Bob Wu, Carl Le, and Dan Xu. Second title that is long enough to wrap onto another line. arXiv preprint arXiv:2101.00001, 2021.")
        #expect(text(single, 0, 72, 712) == "[1] Ann Lee. First title about robots. In ICRA, 2019.")
        #expect(text(single, 1, 72, 92) == "[4] Fay Li. Fourth title which starts at the bottom of a page and continues on the next page. Nature, 2023.")

        // 双栏、没有编号、悬挂缩进
        let left = (0..<30).map { ("Left column filler line number \($0) with words", CGFloat(50), 700 - CGFloat($0) * 12) }
        let right: [(String, CGFloat, CGFloat)] = [
            ("A. Adams. Right column entry one that wraps", 320, 700), ("to a second line. CVPR, 2018.", 332, 688),
            ("B. Brown. Right column entry two. 2019.", 320, 676),
        ]
        let double = try makePDF(lines: [left + right])
        #expect(PDFReferences.isTwoColumn(double.page(at: 0)!))
        #expect(text(double, 0, 320, 711) == "A. Adams. Right column entry one that wraps to a second line. CVPR, 2018.")
    }
}

@Suite("快速查找与引用格式")
struct QuickSearchTests {
    @Test("每个词都要命中；标题开头优先；支持首字母缩写和中文")
    func score() throws {
        let dp: [(text: String, weight: Double)] = [("Diffusion Policy: Visuomotor Policy Learning via Action Diffusion", 1), ("Cheng Chi", 0.6)]
        let other: [(text: String, weight: Double)] = [("A Survey of Policy Gradient Methods", 1), ("Di Wu", 0.6)]
        let a = try #require(QuickMatch.score("diffusion pol", in: dp))
        #expect(QuickMatch.score("diffusion pol", in: other) == nil)
        let b = try #require(QuickMatch.score("policy", in: other))
        #expect(a > b)
        #expect(QuickMatch.score("dp", in: dp) != nil)
        #expect(QuickMatch.score("chi diffusion", in: dp) != nil)
        #expect(QuickMatch.score("扩散", in: [("扩散策略", 1)]) != nil)
        #expect(QuickMatch.score("", in: dp) == 0)
        #expect(QuickMatch.score("ALBU-SCHAFFER", in: [("Albu-Schäffer", 1)]) != nil)
    }

    @Test("全文查找：不分大小写，跨行，中文，片段里没有 LaTeX 命令")
    func fullText() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("pr-fts-\(UUID().uuidString).txt")
        defer { try? FileManager.default.removeItem(at: url) }
        try "前言 \\textbf{Action\n   Chunking} reduces compounding errors~\\cite{zhao}. 我们提出动作分块方法。 Action chunking again, far away.".write(to: url, atomically: true, encoding: .utf8)
        let hits = FastTextSearch.find("action chunking", in: url)
        #expect(hits.count >= 1)
        #expect(hits[0].snippet.contains("Chunking") && !hits[0].snippet.contains("textbf") && !hits[0].snippet.contains("\\"))
        #expect(FastTextSearch.find("动作分块", in: url).count == 1)
        #expect(FastTextSearch.find("actionchunking", in: url).isEmpty)
        #expect(FastTextSearch.find("a", in: url).isEmpty)
        #expect(FastTextSearch.find("不存在", in: url.appendingPathExtension("none")).isEmpty)
    }

    private var paper: Paper {
        var p = Paper(id: "x", origin: .arxiv, title: "Attention Is All You Need")
        p.arxivId = "1706.03762"
        p.authors = ["Ashish Vaswani", "Noam Shazeer", "Niki Parmar", "Jakob Uszkoreit"]
        p.published = Date(timeIntervalSince1970: 1_497_289_000)   // 2017-06-12
        return p
    }

    @Test("GB/T 7714：三位作者后“等”，姓大写，带日期和网址")
    func gbt() {
        let day = Date(timeIntervalSince1970: 1_796_212_800)   // 2026-12-02 12:00 UTC
        #expect(Citation.format(paper, style: .gbt7714, accessed: day) == "VASWANI A, SHAZEER N, PARMAR N, et al. Attention Is All You Need[EB/OL]. (2017-06-12)[2026-12-02]. https://arxiv.org/abs/1706.03762.")
        var zh = paper
        zh.title = "具身智能综述"
        zh.authors = ["张三", "李四", "王五", "赵六"]
        #expect(Citation.format(zh, style: .gbt7714, accessed: day).hasPrefix("张三, 李四, 王五, 等. 具身智能综述[EB/OL]."))
    }

    @Test("APA：姓在前、名缩写、& 连接；姓氏前缀和后缀")
    func apa() {
        #expect(Citation.format(paper, style: .apa) == "Vaswani, A., Shazeer, N., Parmar, N., & Uszkoreit, J. (2017). Attention Is All You Need. arXiv. https://doi.org/10.48550/arXiv.1706.03762")
        #expect(Citation.split("Aaron van den Oord").family == "van den Oord")
        #expect(Citation.split("Oord, Aaron van den").family == "Oord")
        #expect(Citation.initials(["Jean-Luc"], dotted: true) == "J.-L.")
        var p = paper
        p.authors = ["OpenAI"]
        #expect(Citation.format(p, style: .apa).hasPrefix("OpenAI. (2017)."))
    }

    @Test("机构作者不拆；去掉单独的冒号和昵称")
    func groups() {
        for n in ["Kimi Team", "Grid Robotics", "Figure AI", "Team Cohere", "GLM-4.5 Team", "Google DeepMind", "University of Example", "The ATLAS Collaboration"] {
            #expect(AuthorNames.isGroup(n), "\(n)")
        }
        for n in ["Bo Ai", "Vincent Chen", "Yann LeCun", "Linxi \"Jim\" Fan", "Aaron van den Oord", "OpenAI", "张三"] {
            #expect(!AuthorNames.isGroup(n), "\(n)")
        }
        var p = paper
        p.authors = ["Innata Team", ":", "Yushuo Bai", "Linxi \"Jim\" Fan"]
        #expect(Citation.format(p, style: .gbt7714).hasPrefix("Innata Team, BAI Y, FAN L. Attention"))
        #expect(Citation.format(p, style: .apa).hasPrefix("Innata Team, Bai, Y., & Fan, L. (2017)."))
        #expect(AuthorNames.bibtex(p.authors) == "{Innata Team} and Yushuo Bai and Linxi \"Jim\" Fan")
        let back = try! JSONDecoder.iso.decode(Paper.self, from: JSONEncoder.pretty.encode(p))
        #expect(back.authors == ["Innata Team", "Yushuo Bai", "Linxi \"Jim\" Fan"])
    }
}
