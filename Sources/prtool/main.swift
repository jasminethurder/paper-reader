import Foundation
import PaperCore
import PDFKit

// 命令行调试工具：
//   prtool fetch <arxiv链接> <论文目录>
//   prtool segment <论文目录> [显示的单元数]
//   prtool build <论文目录> --fake            （假翻译 + 编译，用于测试排版）
//   prtool translate <论文目录> [--model m] [--effort e] [--limit N] [--concurrency N]
//   prtool align <论文目录>                    （对照模式的段落对齐，打印锚点）
//   prtool models
//   prtool ask "问题" [--model m] [--effort e]

setvbuf(stdout, nil, _IONBF, 0)
let args = Array(CommandLine.arguments.dropFirst())

func option(_ name: String) -> String? {
    guard let i = args.firstIndex(of: name), i + 1 < args.count else { return nil }
    return args[i + 1]
}

func fail(_ s: String) -> Never {
    FileHandle.standardError.write((s + "\n").data(using: .utf8)!)
    exit(1)
}

func ctx(_ files: PaperFiles) -> PaperContext {
    if let data = try? Data(contentsOf: files.metadata), let p = try? JSONDecoder.iso.decode(Paper.self, from: data) {
        return PaperContext(title: p.title, authors: p.authors, abstract: p.abstract, categories: p.categories)
    }
    return PaperContext(title: "", authors: [], abstract: "", categories: [])
}

await ShellEnvironment.shared.load()
HTTPClient.shared.configure(mode: .automatic, custom: "")

guard let cmd = args.first else {
    print("用法见源码注释")
    exit(0)
}

switch cmd {
case "fetch":
    guard args.count >= 3, let id = ArxivID.parse(args[1]) else { fail("用法：prtool fetch <arxiv> <dir>") }
    let dir = URL(fileURLWithPath: args[2])
    let files = PaperFiles(dir: dir)
    try FileManager.default.ensureDirectory(dir)
    let meta = try await ArxivClient.fetchMetadata(id)
    print("标题：\(meta.title)\n作者：\(meta.authors.joined(separator: ", "))\n分类：\(meta.categories)")
    var p = Paper(id: dir.lastPathComponent, origin: .arxiv, title: meta.title)
    p.arxivId = meta.id.base; p.arxivVersion = meta.id.version; p.authors = meta.authors; p.abstract = meta.abstract
    p.categories = meta.categories; p.primaryCategory = meta.primaryCategory; p.published = meta.published
    try await ArxivClient.downloadPDF(meta.id, to: files.originalPDF) { f in print(String(format: "PDF %.0f%%", f * 100)) }
    let kind = try await ArxivClient.downloadSource(meta.id, into: files.sourceDir, workDir: dir)
    p.sourceKind = kind
    try JSONEncoder.pretty.encode(p).write(to: files.metadata)
    print("源码类型：\(kind)")

case "segment":
    guard args.count >= 2 else { fail("用法：prtool segment <dir>") }
    let files = PaperFiles(dir: URL(fileURLWithPath: args[1]))
    let project = try LatexProject.detect(root: files.sourceDir)
    let t0 = Date()
    let flat = try project.flatten()
    let doc = LatexSegmenter().segment(flat, mainName: project.mainName)
    print("主文件 \(project.mainName)，hasBbl=\(project.hasBbl)，展开后 \(flat.utf8.count) 字节，耗时 \(String(format: "%.3f", Date().timeIntervalSince(t0)))s")
    let chars = doc.units.reduce(0) { $0 + $1.source.count }
    print("单元 \(doc.units.count) 个，总字符 \(chars)，占位符 \(doc.placeholders.count) 个")
    let kinds = Dictionary(grouping: doc.units, by: { $0.kind.rawValue }).mapValues(\.count)
    print("类型分布：\(kinds)")
    // 往返校验：不翻译时渲染应与展开后的原文一致
    let back = doc.render(translated: false).text
    print("往返一致：\(back == flat)")
    if back != flat {
        let a = Array(flat.utf8), b = Array(back.utf8)
        var i = 0
        while i < min(a.count, b.count), a[i] == b[i] { i += 1 }
        print("首个差异位置 \(i)：\n原：\(String(decoding: a[max(0, i - 80)..<min(a.count, i + 80)], as: UTF8.self))\n新：\(String(decoding: b[max(0, i - 80)..<min(b.count, i + 80)], as: UTF8.self))")
    }
    let show = Int(args.count > 2 ? args[2] : "6") ?? 6
    for id in doc.unitOrder().prefix(show) {
        if let u = doc.units.first(where: { $0.id == id }) {
            print("\n--- 单元 #\(u.id) [\(u.kind.rawValue)] \(u.source.count) 字符")
            print(u.source.prefix(600))
        }
    }
    try JSONEncoder().encode(doc).write(to: files.segments)

case "build", "translate":
    guard args.count >= 2 else { fail("用法：prtool \(cmd) <dir>") }
    let files = PaperFiles(dir: URL(fileURLWithPath: args[1]))
    let fake = args.contains("--fake")
    var cfg = PipelineConfig(typeset: TypesetOptions(fonts: CJKFontSet.detectDefault()))
    cfg.model = option("--model")
    cfg.effort = option("--effort") ?? "low"
    cfg.concurrency = Int(option("--concurrency") ?? "4") ?? 4
    cfg.useGlossary = !fake && !args.contains("--no-glossary")
    cfg.retranslateAll = args.contains("--fresh")
    if let e = option("--engine") { cfg.preferredEngine = TeXEngine(rawValue: e) }
    let limit = Int(option("--limit") ?? "") ?? Int.max
    let context = ctx(files)
    let pipeline = TranslationPipeline(files: files, ctx: context, config: cfg, makeTranslator: { glossary in
        if fake { return FakeUnitTranslator() }
        let base = Prompts.translationBase(context, glossary: glossary, style: "")
        return LimitedTranslator(inner: CodexUnitTranslator(baseInstructions: base, model: cfg.model, effort: cfg.effort), limit: limit)
    }, progress: { p in
        print(String(format: "[%3.0f%%] %@ %d/%d 失败 %d", p.fraction * 100, p.stage, p.done, p.total, p.failed))
    })
    let t0 = Date()
    // 网页导入的文章走纯文本流水线（按网页结构翻译、排版中文 PDF）
    let outcome: PipelineOutcome
    if FileManager.default.fileExists(atPath: files.webDocument.path) {
        var tcfg = cfg
        tcfg.useGlossary = false
        let text = TextModePipeline(files: files, ctx: context, config: tcfg, makeTranslator: { glossary in
            if fake { return FakeUnitTranslator() }
            return CodexUnitTranslator(baseInstructions: Prompts.plainTranslationBase(context, glossary: glossary), model: cfg.model, effort: cfg.effort)
        }, progress: { p in print(String(format: "[%3.0f%%] %@ %d/%d", p.fraction * 100, p.stage, p.done, p.total)) })
        outcome = try await text.run()
    } else {
        outcome = try await pipeline.run()
    }
    print("\n结果：PDF=\(outcome.pdf?.path ?? "无") 引擎=\(outcome.engine?.rawValue ?? "-") 单元=\(outcome.total) 失败=\(outcome.failed) 回退=\(outcome.reverted) 耗时=\(Int(Date().timeIntervalSince(t0)))s")
    if let t = outcome.titleZh { print("中文标题：\(t)") }
    if let a = outcome.abstractZh { print("中文摘要：\(a.prefix(300))") }
    for e in outcome.compileErrors.prefix(10) { print("错误：\(e.prefix(300))") }
    if let m = outcome.message { print(m) }

case "rebuild":
    // 只重新编译中文 PDF（不重新翻译），回退过的段落会重新尝试
    guard args.count >= 2 else { fail("用法：prtool rebuild <dir>") }
    let files = PaperFiles(dir: URL(fileURLWithPath: args[1]))
    var cfg = PipelineConfig(typeset: TypesetOptions(fonts: CJKFontSet.detectDefault()))
    if let e = option("--engine") { cfg.preferredEngine = TeXEngine(rawValue: e) }
    let pipeline = TranslationPipeline(files: files, ctx: ctx(files), config: cfg, makeTranslator: { _ in FakeUnitTranslator() }, progress: { p in
        print(String(format: "[%3.0f%%] %@", p.fraction * 100, p.stage))
    })
    let t0 = Date()
    let outcome = try await pipeline.rebuildOnly()
    print("\n结果：PDF=\(outcome.pdf?.path ?? "无") 引擎=\(outcome.engine?.rawValue ?? "-") 单元=\(outcome.total) 失败=\(outcome.failed) 回退=\(outcome.reverted) 耗时=\(Int(Date().timeIntervalSince(t0)))s")
    if let m = outcome.message { print(m) }

case "bilingual":
    guard args.count >= 2 else { fail("用法：prtool bilingual <dir>") }
    let files = PaperFiles(dir: URL(fileURLWithPath: args[1]))
    let doc = try JSONDecoder().decode(SegmentedDocument.self, from: Data(contentsOf: files.segments))
    let project = try LatexProject.detect(root: files.sourceDir)
    let mainDir = files.buildDir.appendingPathComponent(project.mainFile.relativePath(from: files.sourceDir)).deletingLastPathComponent()
    BilingualExporter.export(doc, to: files.bilingual, sourceDir: files.sourceDir, buildDir: mainDir)
    let payload = try JSONDecoder().decode(BilingualExporter.Payload.self, from: Data(contentsOf: files.bilingual))
    let kinds = Dictionary(grouping: payload.blocks, by: { $0.t }).mapValues(\.count)
    print("块：\(payload.blocks.count) \(kinds)，标签 \(payload.labels.count)，引用 \(payload.cites.count)，图片 \(payload.images.count)")

case "brief":
    guard args.count >= 2 else { fail("用法：prtool brief <dir>") }
    let files = PaperFiles(dir: URL(fileURLWithPath: args[1]))
    let context = ctx(files)
    let text = String(PaperText.fullText(files: files).prefix(120_000))
    var opts = CodexThreadOptions(model: option("--model"), baseInstructions: Prompts.briefBase, lean: true)
    opts.reasoningSummary = "none"
    let t0 = Date()
    let r = try await CodexService.shared.complete(Prompts.briefRequest(context, fullText: text), options: opts, effort: option("--effort") ?? "medium",
                                                   outputSchema: Prompts.briefSchema, timeout: 900)
    guard let b = Prompts.parseBrief(r.text) else { fail("无法解析：\(r.text.prefix(500))") }
    try JSONEncoder.pretty.encode(b).write(to: files.summaryBrief, options: .atomic)
    print(b.markdown)
    print("\n耗时 \(Int(Date().timeIntervalSince(t0)))s，输入 \(r.inputTokens) tokens，输出 \(r.outputTokens) tokens")

case "cjk":
    var preferred = CJKFontSet.detectDefault()
    if args.contains("--fandol") { preferred = .fandol }
    if let m = option("--main") { preferred.main = m; preferred.mainBold = nil }
    if let sf = option("--sans") { preferred.sans = sf; preferred.sansBold = nil }
    if let it = option("--italic") { preferred.italic = it }
    print("首选字体：\(preferred.summary)")
    let t0 = Date()
    let report = await CJKDoctor.runFullCheck(preferred: preferred, useCache: false)
    for e in report.toolchain.available {
        let pk = report.packages[e] ?? []
        print("\n[\(e.rawValue)] 宏包：" + pk.map { "\($0.file)\($0.found ? "✓" : "✗")" }.joined(separator: " "))
        if let p = report.probes[e] { print("  样张：\(p.summary)（字体：\(p.fonts.summary)）") }
        print("  可用：\(report.usable[e]?.summary ?? "否")")
    }
    if let b = report.best { print("\n推荐：\(b.0.rawValue) + \(b.1.summary)") }
    let hint = CJKDoctor.fixHint(report)
    if !hint.isEmpty { print("建议：\(hint)") }
    print("耗时 \(String(format: "%.1f", Date().timeIntervalSince(t0)))s")

case "import":
    guard args.count >= 3 else { fail("用法：prtool import <文件或文件夹> <论文目录>") }
    let src = URL(fileURLWithPath: args[1])
    let files = PaperFiles(dir: URL(fileURLWithPath: args[2]))
    let work = URL(fileURLWithPath: args[2] + "-work")
    try FileManager.default.ensureDirectory(work)
    let item = try await LocalImporter.analyze(src, workDir: work)
    switch item {
    case .pdf(let u): print("PDF：\(u.lastPathComponent)，前两页 \(LocalImporter.pdfHead(u).count) 字符")
    case .unsupported(_, let why): print("不支持：\(why)")
    case .latex(let root, let pdf, let single):
        print("LaTeX 工程：根目录 \(root.lastPathComponent)，附带 PDF：\(pdf?.lastPathComponent ?? "无")，单文件：\(single?.lastPathComponent ?? "否")")
        try LocalImporter.copyProject(from: root, singleTex: single, to: files.sourceDir)
        let copied = FileManager.default.allFiles(under: files.sourceDir).map { $0.relativePath(from: files.sourceDir) }.sorted()
        print("复制了 \(copied.count) 个文件：\(copied.prefix(12).joined(separator: ", "))\(copied.count > 12 ? " …" : "")")
        let project = try LatexProject.detect(root: files.sourceDir)
        let meta = LocalImporter.metadata(project: project)
        print("主文件：\(project.mainName)\n标题：\(meta.title)\n作者：\(meta.authors.joined(separator: "; "))\n摘要：\(meta.abstract.prefix(160))…")
        if let pdf { try? FileManager.default.copyItem(at: pdf, to: files.originalPDF) }
        if !FileManager.default.fileExists(atPath: files.originalPDF.path) {
            let (u, msg) = await LocalImporter.compileOriginal(files: files, project: project) { print("  " + $0) }
            print(u != nil ? "原文 PDF：\(LatexCompiler.pageCount(u!)) 页" : "原文 PDF 失败：\(msg)")
        }
        var p = Paper(id: files.dir.lastPathComponent, origin: .local, title: meta.title)
        p.authors = meta.authors; p.abstract = meta.abstract; p.sourceKind = .tarball
        try JSONEncoder.pretty.encode(p).write(to: files.metadata)
    }
    try? FileManager.default.removeItem(at: work)

case "align":
    guard args.count >= 2 else { fail("用法：prtool align <dir>") }
    let files = PaperFiles(dir: URL(fileURLWithPath: args[1]))
    guard let data = try? Data(contentsOf: files.segments), let seg = try? JSONDecoder().decode(SegmentedDocument.self, from: data) else { fail("没有 segments.json") }
    guard let a = PDFDocument(url: files.originalPDF), let b = PDFDocument(url: files.translatedPDF) else { fail("缺少 original.pdf 或 translated.pdf") }
    let pairs = PDFAligner.pairs(from: seg)
    let t0 = Date()
    let al = PDFAligner.align(original: a, translated: b, pairs: pairs)
    print("段落 \(pairs.count)，锚点 \(al.anchors.count)（滚动用 \(al.scrollAnchors.count)），原文 \(al.pageCountA) 页，中文 \(al.pageCountB) 页，用时 \(Int(Date().timeIntervalSince(t0) * 1000)) ms")
    for x in al.anchors { print(String(format: "  单元 %3d  原文 %6.3f  中文 %6.3f", x.unit, x.a.position, x.b.position)) }
    let missing = Set(pairs.map(\.unit)).subtracting(al.anchors.map(\.unit)).sorted()
    if !missing.isEmpty { print("未找到：\(missing)") }

case "radar":
    // prtool radar [方向 ID 或名称] [--days N] [--top N] [--prompt] [--topics <topics.json>]
    // --topics：从方向配置文件读取（例如文献库的 radar/topics.json），默认用内置的三个方向
    let key = args.count >= 2 && !args[1].hasPrefix("--") ? args[1] : nil
    var pool = ResearchTopic.defaults
    if let path = option("--topics") {
        guard let data = FileManager.default.contents(atPath: path), let list = try? JSONDecoder().decode([ResearchTopic].self, from: data) else {
            fail("读不了方向配置：\(path)")
        }
        pool = list
    }
    let topics = pool.filter { t in key.map { t.id.contains($0) || t.name.contains($0) } ?? true }
    guard !topics.isEmpty else { fail("没有这个方向，可选：\(pool.map(\.id).joined(separator: ", "))") }
    let cache = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("prtool-radar-cache")
    let top = option("--top").flatMap(Int.init) ?? 15
    for var t in topics {
        if let d = option("--days").flatMap(Int.init) { t.days = d }
        print("\n=== \(t.name)（最近 \(t.days) 天）")
        if let q = t.arxivSearchQuery { print("arXiv 查询：\(q)") }
        let t0 = Date()
        let h = await RadarEngine.collect(topic: t, state: TopicState(), library: RadarLibraryContext(), cacheDir: cache) { print("  \($0)") }
        print("来源：\(h.stats.joined(separator: " · "))，候选 \(h.candidates.count)，用时 \(String(format: "%.1f", Date().timeIntervalSince(t0))) 秒")
        for w in h.warnings { print("  ⚠️ \(w)") }
        let shown = args.contains("--posts") ? Array(h.candidates.filter { $0.kind != .paper }.prefix(top)) : RadarEngine.ruleBasedPicks(h.candidates, count: top)
        for (i, c) in shown.enumerated() {
            let date = Prompts.dateText(c.date)
            print(String(format: "%2d. [%5.1f] ", i + 1, c.score) + "(\(c.kind.label)) \(c.title.prefix(90))\n      \(date) · \(c.source) · \(c.reason ?? "")\n      \(c.url)")
        }
        if args.contains("--prompt") {
            print("\n--- AI 精选提示词 ---\n" + Prompts.radarCuration(topic: t, candidates: Array(h.candidates.prefix(40)), library: []))
        }
    }

case "organize":
    // prtool organize <文献库目录> [--hint 要求] [--prompt]：让 Codex 给未归类的论文出归类方案（只打印，不改动文献库）
    guard args.count >= 2 else { fail("用法：prtool organize <文献库目录> [--hint 要求] [--prompt]") }
    let lib = URL(fileURLWithPath: args[1])
    let ix = FileManager.default.contents(atPath: lib.appendingPathComponent("library.json").path)
        .flatMap { try? JSONDecoder().decode(LibraryIndex.self, from: $0) } ?? LibraryIndex()
    let known = Set(ix.collections.map(\.id))
    let dirs = (try? FileManager.default.contentsOfDirectory(at: lib.appendingPathComponent("papers"), includingPropertiesForKeys: nil)) ?? []
    let unfiled = dirs.compactMap { d in FileManager.default.contents(atPath: d.appendingPathComponent("paper.json").path) }
        .compactMap { try? JSONDecoder.iso.decode(Paper.self, from: $0) }
        .filter { known.isDisjoint(with: $0.collections) }
        .sorted { $0.id < $1.id }
    print("未归类 \(unfiled.count) 篇")
    if args.contains("--prompt") {
        print(Prompts.organizeRequest(papers: unfiled, existing: ix.folderTree().map { ix.folderNames($0.id) }, interests: ResearchTopic.defaults.map(\.name), hint: option("--hint") ?? ""))
    } else if !unfiled.isEmpty {
        let t0 = Date()
        let plan = try await Organizer.plan(papers: unfiled, index: ix, interests: ResearchTopic.defaults.map(\.name), hint: option("--hint") ?? "",
                                            model: option("--model"), effort: option("--effort") ?? "low")
        for (path, items) in Dictionary(grouping: plan, by: \.path).sorted(by: { $0.key.joined() < $1.key.joined() }) {
            print("\n" + (path.isEmpty ? "（拿不准）" : path.joined(separator: " / ") + (ix.findFolder(path) == nil ? "  [新建]" : "")))
            for s in items { print("  - \(unfiled.first { $0.id == s.paperId }!.displayTitle.prefix(80))  ← \(s.reason)") }
        }
        print(String(format: "\n用时 %.0f 秒", Date().timeIntervalSince(t0)))
    }

case "models":
    let models = try await CodexService.shared.listModels()
    for m in models { print("\(m.id)\t\(m.displayName)\t默认=\(m.isDefault)\t强度=\(m.efforts.joined(separator: ","))（默认 \(m.defaultEffort)）") }
    if let rl = await CodexService.shared.rateLimit() { print("额度已用 \(rl.usedPercent)%") }

case "ask":
    guard args.count >= 2 else { fail("用法：prtool ask <问题>") }
    let opts = CodexThreadOptions(model: option("--model"), baseInstructions: nil, developerInstructions: "用中文简洁回答。", lean: true)
    let r = try await CodexService.shared.complete(args[1], options: opts, effort: option("--effort") ?? "low") { ev in
        if case .text(let t) = ev { print("\r\(t.suffix(80))", terminator: "") }
    }
    print("\n\n最终：\(r.text)\ntokens in=\(r.inputTokens) out=\(r.outputTokens)")

default:
    fail("未知命令 \(cmd)")
}

await CodexService.shared.shutdown()

/// 测试用：只翻译前 N 个片段，其余返回空（保持英文）
struct LimitedTranslator: UnitTranslator {
    let inner: UnitTranslator
    let limit: Int
    static let counter = Counter()
    func translate(_ items: [(id: Int, source: String)], retryNote: String?) async throws -> [Int: String] {
        let allowed = await Self.counter.take(items.count, limit: limit)
        if allowed == 0 { return Dictionary(uniqueKeysWithValues: items.map { ($0.id, $0.source) }) }
        return try await inner.translate(Array(items.prefix(allowed)), retryNote: retryNote)
    }
}

actor Counter {
    var used = 0
    func take(_ n: Int, limit: Int) -> Int {
        let a = max(0, min(n, limit - used))
        used += a
        return a
    }
}
