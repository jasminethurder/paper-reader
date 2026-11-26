import Foundation
import Testing
@testable import PaperCore

/// 每个测试用一个独立的临时文献库
private func tempLibrary() throws -> (LibraryStore, URL) {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("pr-tests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let store = LibraryStore(root: root)
    store.prepare()
    return (store, root)
}

@Suite("文献库存储")
struct LibraryStoreTests {
    @Test("异步保存与同步保存按调用顺序落盘")
    func writeOrdering() throws {
        let (store, root) = try tempLibrary()
        defer { try? FileManager.default.removeItem(at: root) }
        var p = Paper(id: "local-a", origin: .local, title: "first")
        store.save(p)
        p.title = "second"
        try store.saveSync(p)
        store.flush()
        #expect(store.loadAllPapers().first?.title == "second")

        p.title = "third"
        try store.saveSync(p)
        p.title = "fourth"
        store.save(p)
        store.flush()
        #expect(store.loadAllPapers().first?.title == "fourth")
    }

    @Test("paper.json 损坏时从 .bak 恢复，并保留损坏文件")
    func recoverFromBackup() throws {
        let (store, root) = try tempLibrary()
        defer { try? FileManager.default.removeItem(at: root) }
        var p = Paper(id: "local-b", origin: .local, title: "v1")
        try store.saveSync(p)
        p.title = "v2"
        try store.saveSync(p)   // 第二次保存时把 v1 备份为 .bak
        let meta = store.files(for: p.id).metadata
        try Data("{ not json".utf8).write(to: meta)

        let result = store.loadLibrary()
        #expect(result.recovered == ["local-b"])
        #expect(result.unreadable.isEmpty)
        #expect(result.papers.first?.title == "v1")
        let siblings = try FileManager.default.contentsOfDirectory(atPath: meta.deletingLastPathComponent().path)
        #expect(siblings.contains { $0.hasPrefix("paper.json.corrupt-") })
    }

    @Test("没有备份的损坏文件：列为无法读取，不删除")
    func unreadableWithoutBackup() throws {
        let (store, root) = try tempLibrary()
        defer { try? FileManager.default.removeItem(at: root) }
        let p = Paper(id: "local-c", origin: .local, title: "x")
        try store.saveSync(p)
        let meta = store.files(for: p.id).metadata
        try Data("garbage".utf8).write(to: meta)
        let result = store.loadLibrary()
        #expect(result.unreadable == ["local-c"])
        #expect(FileManager.default.fileExists(atPath: meta.path))
    }

    @Test("library.json 损坏且无备份：报告并移到一旁，避免被空数据覆盖")
    func corruptIndex() throws {
        let (store, root) = try tempLibrary()
        defer { try? FileManager.default.removeItem(at: root) }
        try Data("{{{".utf8).write(to: store.indexURL)
        let result = store.loadLibrary()
        #expect(result.indexCorrupted)
        #expect(!FileManager.default.fileExists(atPath: store.indexURL.path))
    }
}

@Suite("标注解码")
struct AnnotationDecodingTests {
    @Test("单条坏数据不影响其它标注")
    func lenientList() throws {
        let json = """
        [{"id":"a","kind":"highlight","page":1,"rects":[],"colorHex":"#FFD84D","text":"ok","note":"","createdAt":"2026-01-01T00:00:00Z"},
         {"id":"b","kind":"some-new-kind","page":"oops"},
         42]
        """
        let list = try #require(PaperAnnotation.decodeList(Data(json.utf8)))
        #expect(list.map(\.id) == ["a", "b"])
        #expect(list[1].kind == .highlight)
        #expect(list[1].page == 0)
    }

    @Test("整体无法解析时返回 nil（调用方应保留原文件）")
    func notAList() {
        #expect(PaperAnnotation.decodeList(Data("{\"x\":1}".utf8)) == nil)
    }
}

@Suite("译文复用")
struct TranslationReuseTests {
    func unit(_ id: Int, _ source: String, _ translation: String? = nil) -> TransUnit {
        TransUnit(id: id, kind: .paragraph, source: source, translation: translation,
                  state: translation == nil ? .pending : .done, hash: StableHash.hex(source))
    }

    @Test("占位符重新编号后仍能复用，并换成新编号")
    func renumberedReuse() {
        let old = SegmentedDocument(mainName: "main.tex", template: "", placeholders: ["1": "$a$", "2": "$b$"],
                                    units: [unit(1, "Let [[M1]] and [[M2]] be numbers.", "设 [[M1]] 和 [[M2]] 为数。")])
        // 前文插入了一个新公式：同样的段落里编号变成了 M3、M4
        var new = SegmentedDocument(mainName: "main.tex", template: "", placeholders: ["1": "$z$", "3": "$a$", "4": "$b$"],
                                    units: [unit(1, "New [[M1]] here."), unit(2, "Let [[M3]] and [[M4]] be numbers.")])
        let reused = TranslationPipeline.reuseTranslations(from: old, into: &new, plain: false)
        #expect(reused == 1)
        #expect(new.units[1].translation == "设 [[M3]] 和 [[M4]] 为数。")
        #expect(new.units[0].state == .pending)
    }

    @Test("占位符内容变了（公式被修改）就不复用")
    func changedFormulaNotReused() {
        let old = SegmentedDocument(mainName: "main.tex", template: "", placeholders: ["1": "$a$"],
                                    units: [unit(1, "Let [[M1]] be a number.", "设 [[M1]] 为一个数。")])
        var new = SegmentedDocument(mainName: "main.tex", template: "", placeholders: ["5": "$a^2$"],
                                    units: [unit(1, "Let [[M5]] be a number.")])
        #expect(TranslationPipeline.reuseTranslations(from: old, into: &new, plain: false) == 0)
    }

    @Test("译文里出现映射之外的编号时放弃重编号")
    func renumberRejectsUnknown() {
        #expect(TranslationPipeline.renumber("[[M1]] 与 [[M9]]", map: [1: 3]) == nil)
        #expect(TranslationPipeline.renumber("[[M1]] 与 [[M2]]", map: [1: 3, 2: 4]) == "[[M3]] 与 [[M4]]")
    }
}

@Suite("其它")
struct MiscTests {
    @Test("稳定哈希跨进程一致")
    func stableHash() {
        #expect(StableHash.hex("abc", bytes: 4) == "ba7816bf")
    }

    @Test("Codex 错误分类：限流可重试，额度用尽不重试")
    func errorClassification() {
        #expect(CodexError.turnFailed("Rate limit reached, please retry").isRateLimited)
        #expect(!CodexError.turnFailed("Rate limit reached, please retry").isQuotaOrAuth)
        #expect(CodexError.turnFailed("You've hit your usage limit").isQuotaOrAuth)
        #expect(TranslationPipeline.isFatal(CodexError.turnFailed("You've hit your usage limit")))
        #expect(!TranslationPipeline.isFatal(CodexError.turnFailed("Rate limit reached")))
        #expect(!TranslationPipeline.isFatal(CodexError.stalled(240)))
    }
}

// MARK: - P1

import PDFKit
import CoreText

/// 用 CoreText 生成一份测试 PDF：每页若干段文字，自上而下排列
private func makePDF(_ pages: [[String]]) throws -> PDFDocument {
    let data = NSMutableData()
    var box = CGRect(x: 0, y: 0, width: 612, height: 792)
    let consumer = try #require(CGDataConsumer(data: data))
    let ctx = try #require(CGContext(consumer: consumer, mediaBox: &box, nil))
    let font = CTFontCreateWithName("Helvetica" as CFString, 11, nil)
    for paras in pages {
        ctx.beginPDFPage(nil)
        var y: CGFloat = 740
        for para in paras {
            let attr = NSAttributedString(string: para, attributes: [NSAttributedString.Key(kCTFontAttributeName as String): font])
            let fs = CTFramesetterCreateWithAttributedString(attr)
            let size = CTFramesetterSuggestFrameSizeWithConstraints(fs, CFRange(), nil, CGSize(width: 500, height: 2000), nil)
            let path = CGPath(rect: CGRect(x: 56, y: y - size.height - 2, width: 500, height: size.height + 2), transform: nil)
            CTFrameDraw(CTFramesetterCreateFrame(fs, CFRange(), path, nil), ctx)
            y -= size.height + 40
        }
        ctx.endPDFPage()
    }
    ctx.closePDF()
    return try #require(PDFDocument(data: data as Data))
}

@Suite("对照模式段落对齐")
struct AlignmentTests {
    @Test("从 LaTeX 中取出用于定位的文字")
    func needles() {
        #expect(PDFAligner.needle("We study \\textbf{robust} learning [[M1]] in noisy settings.") == "westudyrobustlearning")
        // 占位符、未知命令处断开，取第一段足够长的文字
        #expect(PDFAligner.needle("[[M1]] Hi \\method{} we propose a new approach to sampling") == "weproposeanewapproachtosampling")
        #expect(PDFAligner.needle("我们提出了一种新的采样方法，[[M1]] 并证明") == "我们提出了一种新的采样方法")
        #expect(PDFAligner.needle("[[M1]] [[M2]]") == nil)
    }

    @Test("在两份分页不同的 PDF 之间找到对应段落，并按段落映射位置")
    func alignAndMap() throws {
        let en = [
            "We study robust learning in noisy settings with many samples and few labels.",
            "Our method combines contrastive pretraining with a calibrated classifier head.",
            "Experiments on three benchmarks show consistent improvements over strong baselines.",
            "We further analyze failure cases and discuss limitations of the approach.",
        ]
        let zh = [
            "我们研究在样本众多而标签稀少的噪声环境中的鲁棒学习问题。",
            "我们的方法将对比预训练与经过校准的分类头结合起来。",
            "在三个基准上的实验表明该方法相对强基线有稳定的提升。",
            "我们进一步分析失败案例，并讨论该方法的局限性。",
        ]
        let original = try makePDF([[en[0], en[1]], [en[2], en[3]]])
        let translated = try makePDF([[zh[0]], [zh[1], zh[2]], [zh[3]]])
        let pairs = (0..<4).map { PDFAligner.Pair(unit: $0 + 1, source: en[$0], translation: zh[$0]) }
        let al = PDFAligner.align(original: original, translated: translated, pairs: pairs)
        try #require(al.anchors.count == 4)
        #expect(al.anchors.map(\.a.page) == [0, 0, 1, 1])
        #expect(al.anchors.map(\.b.page) == [0, 1, 1, 2])
        // 原文第 3 段的位置映射到中文第 3 段
        let third = al.anchors[2]
        #expect(abs(al.map(third.a.position, from: .a) - third.b.position) < 0.001)
        #expect(abs(al.map(third.b.position, from: .b) - third.a.position) < 0.001)
        // 映射单调、端点合理
        #expect(al.map(0, from: .a) == 0)
        var last = -1.0
        for k in 0...40 {
            let v = al.map(Double(k) / 20, from: .a)
            #expect(v >= last)
            last = v
        }
        #expect(last < Double(al.pageCountB))
        // 点击原文第 2 段中间：对应锚点是第 2 段
        let second = al.anchors[1].a
        #expect(al.anchor(containingPage: second.page, offset: second.offset + 0.01, x: 0.5, side: .a)?.unit == 2)
    }

    @Test("双栏：滚动只用纵向单调的锚点，点击按“页 → 栏 → 位置”的阅读顺序定位")
    func twoColumn() {
        func spot(_ page: Int, _ y: Double, _ x: Double) -> PDFAlignment.Spot { .init(page: page, offset: y, x: x, location: 0, length: 1) }
        // 左栏 3 段、右栏 2 段（右栏的开头在纵向上“回跳”）
        let anchors: [PDFAlignment.Anchor] = [
            .init(unit: 1, a: spot(0, 0.1, 0.1), b: spot(0, 0.1, 0.1)),
            .init(unit: 2, a: spot(0, 0.4, 0.1), b: spot(0, 0.5, 0.1)),
            .init(unit: 3, a: spot(0, 0.7, 0.1), b: spot(1, 0.1, 0.1)),
            .init(unit: 4, a: spot(0, 0.15, 0.55), b: spot(1, 0.4, 0.1)),
            .init(unit: 5, a: spot(0, 0.6, 0.55), b: spot(1, 0.8, 0.1)),
        ]
        let al = PDFAlignment(anchors: anchors, pageCountA: 1, pageCountB: 2)
        let chainA = al.scrollAnchors.map(\.a.position)
        #expect(chainA == chainA.sorted())
        #expect(al.scrollAnchors.count >= 3)
        // 点在右栏中部 → 第 4 段；点在左栏底部 → 第 3 段
        #expect(al.anchor(containingPage: 0, offset: 0.3, x: 0.7, side: .a)?.unit == 4)
        #expect(al.anchor(containingPage: 0, offset: 0.8, x: 0.2, side: .a)?.unit == 3)
        // 在中文 PDF（单栏）第 2 页中部 → 第 4 段
        #expect(al.anchor(containingPage: 1, offset: 0.5, x: 0.9, side: .b)?.unit == 4)
    }
}

@Suite("筛选与智能分类")
struct FilterTests {
    func paper(year: Int?, status: ReadingStatus = .unread, translated: Bool = false, rating: Int = 0, starred: Bool = false) -> Paper {
        var p = Paper(id: UUID().uuidString, origin: .local, title: "t")
        if let year { p.published = Calendar(identifier: .gregorian).date(from: DateComponents(year: year, month: 6, day: 1)) }
        p.status = status
        p.translation.status = translated ? .done : .none
        p.rating = rating
        p.starred = starred
        return p
    }

    @Test("各项条件")
    func matches() {
        var f = PaperFilter()
        #expect(f.isEmpty && f.matches(paper(year: nil)))
        f.yearFrom = 2023
        #expect(!f.matches(paper(year: 2022)) && f.matches(paper(year: 2024)) && !f.matches(paper(year: nil)))
        f.yearTo = 2024
        #expect(!f.matches(paper(year: 2025)))
        f = PaperFilter()
        f.statuses = [.reading, .finished]
        #expect(!f.matches(paper(year: nil)) && f.matches(paper(year: nil, status: .reading)))
        f = PaperFilter()
        f.translated = .no
        #expect(f.matches(paper(year: nil)) && !f.matches(paper(year: nil, translated: true)))
        f = PaperFilter()
        f.minRating = 4
        f.starredOnly = true
        #expect(!f.matches(paper(year: nil, rating: 5)) && f.matches(paper(year: nil, rating: 4, starred: true)))
        #expect(f.summary == ["4 星以上", "收藏"])
    }

    @Test("智能分类：搜索词 + 筛选，旧数据缺字段也能读")
    func smart() throws {
        var f = PaperFilter()
        f.translated = .yes
        let sc = SmartCollection(name: "s", query: "diffusion  model", filter: f)
        var p = paper(year: 2024, translated: true)
        p.title = "Diffusion Model Distillation"
        #expect(sc.matches(p, blob: p.searchBlob))
        p.translation.status = .none
        #expect(!sc.matches(p, blob: p.searchBlob))
        let decoded = try JSONDecoder().decode(LibraryIndex.self, from: Data(#"{"version":1,"collections":[],"smartCollections":[{"name":"x"}]}"#.utf8))
        #expect(decoded.smartCollections.first?.name == "x")
        #expect(decoded.smartCollections.first?.filter.isEmpty == true)
    }
}

@Suite("笔记页码链接")
struct NoteLinkTests {
    @Test("“第 N 页”变成链接，代码块里不变")
    func linkify() {
        let md = "> 摘录\n> —— 第 3 页\n\n（第 12 页（中文 PDF））\n```\n第 5 页\n```"
        let out = NoteLinks.linkify(md)
        #expect(out.contains("[第 3 页](pr-page:original:3)"))
        #expect(out.contains("[第 12 页（中文 PDF）](pr-page:translated:12)"))
        #expect(out.contains("```\n第 5 页\n```"))
        #expect(NoteLinks.parse("pr-page:translated:12")! == ("translated", 12))
        #expect(NoteLinks.parse("pr-page:original:0") == nil)
    }
}

// MARK: - 网页导入

@Suite("网页导入")
struct WebImportTests {
    static let sampleJSON = #"""
    {"url":"https://example.com/blog/report","title":"Report X: Understand More","subtitle":"A subtitle here","authors":["Example Team"],
     "date":"2026-11-23T08:00:00.000Z","siteName":"example.com","description":"","bibtex":"","pdfURL":"","arxivId":"","lang":"en",
     "blocks":[
      {"k":"fig","img":"https://example.com/a.png","video":"https://example.com/v.mp4","caption":"Demo video of the robot."},
      {"k":"h","level":2,"text":"Introduction"},
      {"k":"p","text":"We study robust learning with many robots and few labels in the real world."},
      {"k":"li","text":"First contribution of the work."},
      {"k":"fig","link":"https://example.com/chart.html","caption":"Interactive scaling chart."},
      {"k":"code","text":"pip install x"},
      {"k":"table","text":"A | B\n1 | 2","caption":"Results table."},
      {"k":"p","text":"12.5"},
      {"k":"h","level":2,"text":"References"},
      {"k":"li","text":"Some paper (2025)","ref":true},
      {"k":"newkind","text":"unknown block kinds are kept as text"}
     ]}
    """#

    func doc() throws -> WebDocument { try JSONDecoder().decode(WebDocument.self, from: Data(Self.sampleJSON.utf8)) }

    @Test("解析提取结果、需要翻译的内容、引用信息")
    func model() throws {
        let d = try doc()
        #expect(d.bibtex == nil && d.pdfURL == nil && d.arxivId == nil)
        #expect(d.publishedDate != nil)
        let keys = d.translatableItems.map(\.key)
        // 标题、副标题、视频说明、标题、段落、列表项、图注、表注、“References” 标题；不含代码、表格内容、纯数字、参考文献条目
        #expect(keys == ["title", "subtitle", "c0", "t1", "t2", "t3", "c4", "c6", "t8"])
        #expect(d.citation.contains("@misc{") && d.citation.contains("url = {https://example.com/blog/report}"))
        #expect(d.fullText.contains("## Introduction"))
    }

    @Test("链接规范化：去掉跟踪参数与锚点，ID 稳定")
    func urls() {
        let u = WebURL.normalize("https://x2robot.com/blogs/wall-oss-1-en/?utm_source=chatgpt.com#top")
        #expect(u?.absoluteString == "https://x2robot.com/blogs/wall-oss-1-en/")
        #expect(WebURL.normalize("example.com/a?id=3&utm_medium=x")?.absoluteString == "https://example.com/a?id=3")
        #expect(WebURL.normalize("not a url") == nil)
        #expect(WebURL.paperId(for: u!) == WebURL.paperId(for: WebURL.normalize("https://x2robot.com/blogs/wall-oss-1-en/?utm_source=x")!))
    }

    /// 生成一张测试用的 PNG 图片
    func writePNG(to url: URL) throws {
        let ctx = try #require(CGContext(data: nil, width: 400, height: 240, bitsPerComponent: 8, bytesPerRow: 0,
                                          space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        ctx.setFillColor(CGColor(red: 0.2, green: 0.5, blue: 0.9, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: 400, height: 240))
        let img = try #require(ctx.makeImage())
        let dest = try #require(CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(dest, img, nil)
        #expect(CGImageDestinationFinalize(dest))
    }

    @Test("排成原文 PDF 与中文 PDF：分页、图片、文字可提取")
    func render() throws {
        var d = try doc()
        // 加长正文，确保跨页
        for k in 0..<40 { d.blocks.insert(.init(k: "p", text: "Paragraph \(k) about calibrated contrastive learning under label noise, repeated to fill the page with enough text for pagination."), at: 3) }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("pr-web-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try writePNG(to: dir.appendingPathComponent("0.png"))
        d.blocks[0].image = "0.png"
        let en = dir.appendingPathComponent("en.pdf")
        let pages = try WebPDFRenderer.render(d, imagesDir: dir, to: en)
        #expect(pages >= 2)
        let enDoc = try #require(PDFDocument(url: en))
        #expect(enDoc.pageCount == pages)
        #expect(enDoc.string?.contains("Report X: Understand More") == true)
        #expect(enDoc.string?.contains("Paragraph 39") == true)

        let zh = dir.appendingPathComponent("zh.pdf")
        try WebPDFRenderer.render(d, imagesDir: dir, translations: ["title": "报告 X：理解更多", "t\(1 + 40)": "引言"], to: zh)
        let zhText = try #require(PDFDocument(url: zh)?.string)
        #expect(zhText.contains("报告 X：理解更多"))
        #expect(zhText.contains("引言"))
    }

    @Test("网页文章的翻译流程：双语对照 + 中文 PDF + 分段文件")
    func pipeline() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("pr-webpipe-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let files = PaperFiles(dir: dir)
        try FileManager.default.createDirectory(at: files.webImagesDir, withIntermediateDirectories: true)
        var d = try doc()
        try writePNG(to: files.webImagesDir.appendingPathComponent("0.png"))
        d.blocks[0].image = "0.png"
        try d.save(to: files.webDocument)
        try WebPDFRenderer.render(d, imagesDir: files.webImagesDir, to: files.originalPDF)

        var cfg = PipelineConfig(typeset: TypesetOptions(fonts: CJKFontSet.detectDefault()))
        cfg.useGlossary = false
        let pipeline = TextModePipeline(files: files, ctx: PaperContext(title: d.title, authors: d.authors, abstract: "", categories: []),
                                        config: cfg, makeTranslator: { _ in FakeUnitTranslator() }, progress: { _ in })
        let outcome = try await pipeline.run()
        #expect(outcome.total == 9 && outcome.failed == 0)
        #expect(outcome.pdf != nil)
        #expect(outcome.titleZh == "【译文】Report X: Understand More")
        let zhText = try #require(PDFDocument(url: files.translatedPDF)?.string)
        #expect(zhText.contains("【译文】We study robust learning"))
        let bilingual = try String(contentsOf: files.bilingual, encoding: .utf8)
        #expect(bilingual.contains("\"kind\":\"img\"") && bilingual.contains("\"kind\":\"video\"") && bilingual.contains("\"kind\":\"code\""))
        #expect(bilingual.contains("\"kind\":\"ref\""))
        #expect(FileManager.default.fileExists(atPath: files.segments.path))
    }
}
