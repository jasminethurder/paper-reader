import Foundation

/// 翻译器抽象：输入若干片段，返回模型的原始输出（按片段 id）
public protocol UnitTranslator: Sendable {
    func translate(_ items: [(id: Int, source: String)], retryNote: String?) async throws -> [Int: String]
}

/// 通过 Codex 翻译
public struct CodexUnitTranslator: UnitTranslator {
    public var baseInstructions: String
    public var model: String?
    public var effort: String?
    public init(baseInstructions: String, model: String?, effort: String?) {
        self.baseInstructions = baseInstructions
        self.model = model
        self.effort = effort
    }
    public func translate(_ items: [(id: Int, source: String)], retryNote: String?) async throws -> [Int: String] {
        var opts = CodexThreadOptions(model: model, baseInstructions: baseInstructions, lean: true)
        opts.reasoningSummary = "none"
        let prompt = Prompts.translationBatch(items, retryNote: retryNote)
        let r = try await CodexService.shared.complete(prompt, options: opts, effort: effort, timeout: 1200)
        return Prompts.parseSegments(r.text)
    }
}

/// 测试用：不调用模型，给每段加上中文前缀
public struct FakeUnitTranslator: UnitTranslator {
    public init() {}
    public func translate(_ items: [(id: Int, source: String)], retryNote: String?) async throws -> [Int: String] {
        var out: [Int: String] = [:]
        for it in items { out[it.id] = "【译文】" + it.source }
        return out
    }
}

public struct PipelineConfig: Sendable {
    public var preferredEngine: TeXEngine?
    public var typeset: TypesetOptions
    public var batchChars: Int = 5000
    public var maxBatchItems: Int = 40
    public var concurrency: Int = 4
    public var maxRepairRounds: Int = 6
    public var useGlossary: Bool = true
    public var model: String?
    public var effort: String?
    public var style: String = ""
    public var retranslateAll: Bool = false
    /// 纯文本模式（无 LaTeX 源码）：不做 LaTeX 转义校验
    public var plainText: Bool = false
    public init(typeset: TypesetOptions) { self.typeset = typeset }
}

public struct PipelineProgress: Sendable {
    public var stage: String
    public var fraction: Double
    public var done: Int = 0
    public var total: Int = 0
    public var failed: Int = 0
}

public struct PipelineOutcome: Sendable {
    public var pdf: URL?
    public var engine: TeXEngine?
    public var total: Int = 0
    public var failed: Int = 0
    public var reverted: Int = 0
    public var compileErrors: [String] = []
    public var titleZh: String?
    public var abstractZh: String?
    public var message: String?
}

public enum PipelineError: LocalizedError {
    case noSource
    case aborted(String)
    public var errorDescription: String? {
        switch self {
        case .noSource: return "这篇论文没有 LaTeX 源码"
        case .aborted(let s): return s
        }
    }
}

/// LaTeX 翻译流水线：解析 → 术语表 → 分批翻译（并行）→ 校验/重试 → 编译（自动回退出错段落）
public final class TranslationPipeline: @unchecked Sendable {
    public let files: PaperFiles
    public let ctx: PaperContext
    public var config: PipelineConfig
    let makeTranslator: @Sendable ([GlossaryEntry]) -> UnitTranslator
    let progress: @Sendable (PipelineProgress) -> Void
    private var logLines: [String] = []
    private let store: LibraryStore?
    /// 实际使用的排版设置（中文字体可能因检查结果被自动替换）
    private var typeset: TypesetOptions
    private var cjkProblems: [String] = []

    public init(files: PaperFiles, ctx: PaperContext, config: PipelineConfig, store: LibraryStore? = nil,
                makeTranslator: @escaping @Sendable ([GlossaryEntry]) -> UnitTranslator,
                progress: @escaping @Sendable (PipelineProgress) -> Void) {
        self.files = files
        self.ctx = ctx
        self.config = config
        self.store = store
        self.makeTranslator = makeTranslator
        self.progress = progress
        self.typeset = config.typeset
    }

    func log(_ s: String) {
        let line = "[\(ISO8601DateFormatter().string(from: Date()))] \(s)"
        logLines.append(line)
        try? FileManager.default.ensureDirectory(files.logsDir)
        try? (logLines.joined(separator: "\n") + "\n").write(to: files.translateLog, atomically: true, encoding: .utf8)
    }

    // MARK: 1. 解析

    public func prepare() throws -> (LatexProject, SegmentedDocument) {
        let project = try LatexProject.detect(root: files.sourceDir)
        let flat = try project.flatten()
        var doc = LatexSegmenter().segment(flat, mainName: project.mainName)
        log("主文件：\(project.mainName)，翻译单元 \(doc.units.count) 个，占位符 \(doc.placeholders.count) 个")
        // 合并已有译文（断点续翻）
        if !config.retranslateAll, let old = try? JSONDecoder().decode(SegmentedDocument.self, from: Data(contentsOf: files.segments)) {
            var byHash: [String: TransUnit] = [:]
            for u in old.units where u.state == .done && u.translation != nil { byHash[u.hash] = u }
            var reused = 0
            for k in doc.units.indices {
                if let o = byHash[doc.units[k].hash] {
                    // 占位符编号可能不同：只有当原文完全相同才复用
                    if o.source == doc.units[k].source {
                        doc.units[k].translation = o.translation
                        doc.units[k].state = .done
                        reused += 1
                    }
                }
            }
            if reused > 0 { log("复用已有译文 \(reused) 段") }
        }
        try save(doc)
        // 供 AI 使用的全文
        let body = doc.bodyText(translated: false)
        try? TextFile.write(body, to: files.fulltext)
        return (project, doc)
    }

    func save(_ doc: SegmentedDocument) throws {
        let data = try JSONEncoder().encode(doc)
        try data.write(to: files.segments, options: .atomic)
    }

    // MARK: 2. 术语表

    public func loadOrBuildGlossary(doc: SegmentedDocument) async -> [GlossaryEntry] {
        if let data = try? Data(contentsOf: files.glossary), let g = try? JSONDecoder().decode([GlossaryEntry].self, from: data), !g.isEmpty {
            return g
        }
        guard config.useGlossary else { return [] }
        // 取正文开头约 6000 字符（引言部分）
        let order = doc.unitOrder()
        var excerpt = ""
        let byId = Dictionary(uniqueKeysWithValues: doc.units.map { ($0.id, $0) })
        for id in order {
            guard let u = byId[id] else { continue }
            excerpt += u.source + "\n\n"
            if excerpt.count > 6000 { break }
        }
        do {
            var opts = CodexThreadOptions(model: config.model, baseInstructions: Prompts.glossaryBase, lean: true)
            opts.reasoningSummary = "none"
            let r = try await CodexService.shared.complete(Prompts.glossaryRequest(ctx, excerpt: excerpt), options: opts, effort: config.effort, outputSchema: Prompts.glossarySchema, timeout: 600)
            let terms = Self.parseGlossary(r.text)
            if !terms.isEmpty {
                try? JSONEncoder.pretty.encode(terms).write(to: files.glossary, options: .atomic)
                log("术语表：\(terms.count) 条")
            }
            return terms
        } catch {
            log("术语表生成失败：\(error.localizedDescription)")
            return []
        }
    }

    static func parseGlossary(_ text: String) -> [GlossaryEntry] {
        var t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let a = t.firstIndex(of: "{"), let b = t.lastIndex(of: "}") { t = String(t[a...b]) }
        guard let data = t.data(using: .utf8), let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let arr = obj["terms"] as? [[String: Any]] else { return [] }
        var seen = Set<String>()
        return arr.compactMap { d in
            guard let en = d["en"] as? String, let zh = d["zh"] as? String, !en.isEmpty, !zh.isEmpty else { return nil }
            guard seen.insert(en.lowercased()).inserted else { return nil }
            return GlossaryEntry(en: en, zh: zh)
        }
    }

    // MARK: 3. 翻译

    struct Batch: Sendable {
        var items: [(id: Int, source: String)]
        var retryNote: String?
    }

    func makeBatches(_ units: [TransUnit]) -> [Batch] {
        var batches: [Batch] = []
        var cur: [(id: Int, source: String)] = []
        var size = 0
        for u in units {
            let len = u.source.count
            if !cur.isEmpty && (size + len > config.batchChars || cur.count >= config.maxBatchItems) {
                batches.append(Batch(items: cur))
                cur = []
                size = 0
            }
            cur.append((u.id, u.source))
            size += len
        }
        if !cur.isEmpty { batches.append(Batch(items: cur)) }
        return batches
    }

    static func isFatal(_ error: Error) -> Bool {
        if error is CancellationError { return true }
        if case CodexError.cancelled = error { return true }
        if case CodexError.notInstalled = error { return true }
        if case CodexError.notLoggedIn = error { return true }
        let msg = error.localizedDescription.lowercased()
        return msg.contains("usage limit") || msg.contains("rate limit") || msg.contains("unauthorized") || msg.contains("401") || msg.contains("login") || msg.contains("quota")
    }

    public func translate(_ doc: inout SegmentedDocument, glossary: [GlossaryEntry], fractionRange: ClosedRange<Double>) async throws {
        let translator = makeTranslator(glossary)
        let order = doc.unitOrder()
        var index: [Int: Int] = [:]
        for (k, u) in doc.units.enumerated() { index[u.id] = k }
        let total = doc.units.count
        func report(_ stage: String) {
            let done = doc.units.filter { $0.state == .done }.count
            let failed = doc.units.filter { $0.state == .failed }.count
            let f = total == 0 ? 1 : Double(done + failed) / Double(total)
            progress(PipelineProgress(stage: stage, fraction: fractionRange.lowerBound + (fractionRange.upperBound - fractionRange.lowerBound) * f, done: done, total: total, failed: failed))
        }

        // 第一轮：批量翻译
        let pending = order.compactMap { index[$0] }.map { doc.units[$0] }.filter { $0.state == .pending || $0.state == .failed }
        var batches = makeBatches(pending)
        log("待翻译 \(pending.count) 段，分 \(batches.count) 批，并发 \(config.concurrency)")
        report("翻译中")

        func apply(_ result: [Int: String], batch: Batch, doc: inout SegmentedDocument) {
            for it in batch.items {
                guard let k = index[it.id] else { continue }
                if let raw = result[it.id] {
                    let v = config.plainText ? TranslationValidator.validatePlain(source: it.source, translation: raw)
                                             : TranslationValidator.validate(source: it.source, translation: raw)
                    if let t = v.text {
                        doc.units[k].translation = t
                        doc.units[k].state = .done
                        doc.units[k].error = nil
                    } else {
                        doc.units[k].state = .failed
                        doc.units[k].error = v.problem
                    }
                } else {
                    doc.units[k].state = .failed
                    doc.units[k].error = "模型输出中缺少该片段"
                }
            }
        }

        for pass in 0..<2 {
            if batches.isEmpty { break }
            var fatal: Error? = nil
            try await withThrowingTaskGroup(of: (Int, [Int: String]?, String?).self) { group in
                var next = 0
                func addTask() {
                    guard next < batches.count else { return }
                    let bi = next
                    let batch = batches[bi]
                    next += 1
                    group.addTask {
                        var lastErr: Error?
                        for attempt in 0..<3 {
                            try Task.checkCancellation()
                            do {
                                let r = try await translator.translate(batch.items, retryNote: batch.retryNote)
                                return (bi, r, nil)
                            } catch {
                                lastErr = error
                                if Self.isFatal(error) { throw error }
                                try await Task.sleep(nanoseconds: UInt64(2_000_000_000 * (attempt + 1)))
                            }
                        }
                        return (bi, nil, lastErr?.localizedDescription ?? "未知错误")
                    }
                }
                for _ in 0..<max(1, config.concurrency) { addTask() }
                while true {
                    let item: (Int, [Int: String]?, String?)?
                    do {
                        item = try await group.next()
                    } catch {
                        fatal = error
                        group.cancelAll()
                        break
                    }
                    guard let (bi, result, err) = item else { break }
                    if let result {
                        apply(result, batch: batches[bi], doc: &doc)
                    } else {
                        log("第 \(bi + 1) 批失败：\(err ?? "")")
                        for it in batches[bi].items {
                            if let k = index[it.id] { doc.units[k].state = .failed; doc.units[k].error = err }
                        }
                    }
                    try? save(doc)
                    report(pass == 0 ? "翻译中" : "重试未通过校验的段落")
                    addTask()
                }
            }
            if let fatal { throw fatal }
            try Task.checkCancellation()

            // 第二轮：逐段重试未通过校验的片段，附上错误原因
            let failed = doc.units.filter { $0.state == .failed }
            if failed.isEmpty || pass == 1 { break }
            log("\(failed.count) 段未通过校验，逐段重试")
            batches = failed.map { u in
                Batch(items: [(u.id, u.source)], retryNote: "上一次的译文有问题：\(u.error ?? "格式错误")。请严格保留每个 [[Mn]] 占位符和 LaTeX 命令，花括号要配对。")
            }
        }
        let failedCount = doc.units.filter { $0.state == .failed }.count
        if failedCount > 0 { log("最终有 \(failedCount) 段未能翻译，将保留英文原文") }
    }

    // MARK: 4. 编译

    struct BaselineInfo {
        var engine: TeXEngine?
        var errorSet: Set<String>
    }

    static func normalizeError(_ e: CompileError) -> String {
        var first = e.message.components(separatedBy: "\n").first ?? e.message
        if let r = first.range(of: #"^[^:]+:\d+:\s*"#, options: .regularExpression) { first.removeSubrange(r) }
        return first.trimmingCharacters(in: .whitespaces)
    }

    func engineOrder(_ tc: TeXToolchain) -> [TeXEngine] {
        var order: [TeXEngine] = []
        if let p = config.preferredEngine, tc.available.contains(p) { order.append(p) }
        for e in [TeXEngine.xelatex, .tectonic, .pdflatex] where tc.available.contains(e) && !order.contains(e) { order.append(e) }
        return order
    }

    func prepareBuildDir() throws {
        let fm = FileManager.default
        if fm.fileExists(atPath: files.buildDir.path) { try fm.removeItem(at: files.buildDir) }
        try fm.copyItem(at: files.sourceDir, to: files.buildDir)
    }

    func writeMain(_ text: String, project: LatexProject, engine: TeXEngine) throws -> Int {
        let injected = LatexInjector.inject(text, engine: engine, options: typeset)
        let rel = project.mainFile.relativePath(from: files.sourceDir)
        try TextFile.write(injected, to: files.buildDir.appendingPathComponent(rel))
        return injected.components(separatedBy: "\n").count - text.components(separatedBy: "\n").count
    }

    var buildMainDir: (LatexProject) -> URL {
        { p in self.files.buildDir.appendingPathComponent(p.mainFile.relativePath(from: self.files.sourceDir)).deletingLastPathComponent() }
    }

    /// 编译原文（注入中文支持但不翻译），选出能用的引擎并记录原文自身的错误
    public func baseline(_ doc: SegmentedDocument, project: LatexProject) async throws -> (TeXEngine?, Set<String>) {
        let tc = TeXToolchain.detect()
        guard tc.hasAny else { return (nil, []) }
        try prepareBuildDir()
        let original = doc.render(translated: false).text
        for engine in engineOrder(tc) {
            // 先用中文样张确认这个引擎能正常显示中文（避免生成满是方块的 PDF）
            progress(PipelineProgress(stage: "检查中文排版环境（\(engine.rawValue)）", fraction: 0.05))
            let (fonts, probe) = await CJKDoctor.resolveFonts(preferred: config.typeset.fonts, engine: engine, toolchain: tc)
            guard let fonts else {
                let msg = "\(engine.rawValue) 无法正常排版中文：\(probe.summary)"
                log(msg)
                cjkProblems.append(msg)
                continue
            }
            if engine != .pdflatex && fonts != config.typeset.fonts {
                log("部分中文字体不可用，已自动改用：\(fonts.summary)")
            }
            typeset.fonts = fonts
            progress(PipelineProgress(stage: "检查原文能否编译（\(engine.rawValue)）", fraction: 0.06))
            _ = try writeMain(original, project: project, engine: engine)
            let r = await LatexCompiler.compile(dir: buildMainDir(project), mainName: project.mainName, engine: engine, toolchain: tc, hadBbl: project.hasBbl)
            log("原文编译（\(engine.rawValue)）：\(r.succeeded ? "成功" : "失败")，\(r.pageCount) 页，\(r.errors.count) 个错误，\(String(format: "%.1f", r.duration))s")
            if r.succeeded {
                return (engine, Set(r.errors.map(Self.normalizeError)))
            }
            try? r.log.write(to: files.logsDir.appendingPathComponent("baseline-\(engine.rawValue).log"), atomically: true, encoding: .utf8)
        }
        return (nil, [])
    }

    public func build(_ doc: inout SegmentedDocument, project: LatexProject, engine: TeXEngine, baselineErrors: Set<String>, fractionRange: ClosedRange<Double>) async throws -> CompileResult? {
        let tc = TeXToolchain.detect()
        try? FileManager.default.ensureDirectory(files.logsDir)
        var last: CompileResult?
        var index: [Int: Int] = [:]
        for (k, u) in doc.units.enumerated() { index[u.id] = k }
        for round in 0..<config.maxRepairRounds {
            try Task.checkCancellation()
            let frac = fractionRange.lowerBound + (fractionRange.upperBound - fractionRange.lowerBound) * Double(round) / Double(config.maxRepairRounds)
            progress(PipelineProgress(stage: round == 0 ? "编译中文 PDF" : "修复编译错误（第 \(round) 轮）", fraction: frac))
            let rendered = doc.render(translated: true)
            let offset = try writeMain(rendered.text, project: project, engine: engine)
            let r = await LatexCompiler.compile(dir: buildMainDir(project), mainName: project.mainName, engine: engine, toolchain: tc, hadBbl: project.hasBbl) { stage in
                self.progress(PipelineProgress(stage: stage, fraction: frac))
            }
            last = r
            try? r.log.write(to: files.compileLog, atomically: true, encoding: .utf8)
            let newErrors = r.errors.filter { !baselineErrors.contains(Self.normalizeError($0)) }
            log("译文编译第 \(round + 1) 次：\(r.succeeded ? "生成 PDF \(r.pageCount) 页" : "失败")，新增错误 \(newErrors.count) 个")
            var culprits = Set<Int>()
            for e in newErrors {
                guard let line = e.line else { continue }
                if let u = rendered.unit(atLine: line - offset), let k = index[u], doc.units[k].state == .done {
                    culprits.insert(u)
                    log("  第 \(line) 行错误归因于单元 #\(u)：\(e.message.prefix(160))")
                }
            }
            if culprits.isEmpty {
                // 检查最终 PDF 是否有中文缺字（会显示为方块）
                let missing = CJKDoctor.missingCJKCount(in: r.log)
                if missing > 0 && engine != .pdflatex && !typeset.fonts.isFandol && round < config.maxRepairRounds - 1 {
                    log("中文 PDF 有 \(missing) 处缺字（字体：\(typeset.fonts.summary)），改用 Fandol 字体重新编译")
                    typeset.fonts = .fandol
                    continue
                }
                if missing > 0 {
                    let msg = "中文 PDF 中有 \(missing) 处字符缺字，可能显示为方块。请在 设置 → 排版 中运行“中文排版检查”。"
                    log(msg)
                    cjkProblems.append(msg)
                }
                break
            }
            for u in culprits {
                if let k = index[u] { doc.units[k].state = .reverted; doc.units[k].error = "导致编译错误，已回退为原文" }
            }
            try? save(doc)
        }
        return last
    }

    // MARK: 完整流程

    public func run() async throws -> PipelineOutcome {
        progress(PipelineProgress(stage: "解析 LaTeX 源码", fraction: 0.02))
        var (project, doc) = try prepare()
        var outcome = PipelineOutcome()

        let (engine, baseErrors) = try await baseline(doc, project: project)
        if engine == nil { log("原文无法用现有 TeX 引擎编译，将只生成双语对照视图") }

        progress(PipelineProgress(stage: "提取术语表", fraction: 0.08))
        let glossary = await loadOrBuildGlossary(doc: doc)
        try Task.checkCancellation()

        try await translate(&doc, glossary: glossary, fractionRange: 0.1...0.86)
        try Task.checkCancellation()

        if let engine {
            let r = try await build(&doc, project: project, engine: engine, baselineErrors: baseErrors, fractionRange: 0.86...0.98)
            if let r, let pdf = r.pdf {
                try? FileManager.default.copyReplacing(pdf, to: files.translatedPDF)
                outcome.pdf = files.translatedPDF
                outcome.engine = engine
            } else {
                outcome.message = "中文 PDF 编译失败，可查看编译日志，或使用“AI 修复编译”。"
            }
            outcome.compileErrors = (r?.errors ?? []).filter { !baseErrors.contains(Self.normalizeError($0)) }.map(\.message)
        } else if !cjkProblems.isEmpty {
            outcome.message = "中文排版环境有问题，已先生成双语对照视图：" + cjkProblems.joined(separator: "；") + "。请在 设置 → 排版 中运行“中文排版检查”查看修复方法，修好后用“仅重新编译中文 PDF”即可。"
        } else {
            outcome.message = TeXToolchain.detect().hasAny ? "原文本身无法编译（可能依赖特殊宏包），已生成双语对照视图。" : "未检测到 TeX 环境，已生成双语对照视图。可在设置中安装 TeX 后重新编译。"
        }
        if outcome.pdf != nil, let warn = cjkProblems.last(where: { $0.contains("缺字") }) { outcome.message = warn }

        try save(doc)
        BilingualExporter.export(doc, to: files.bilingual, sourceDir: files.sourceDir, buildDir: buildMainDir(project))
        outcome.total = doc.units.count
        outcome.failed = doc.units.filter { $0.state == .failed }.count
        outcome.reverted = doc.units.filter { $0.state == .reverted }.count
        outcome.titleZh = doc.units.first { $0.kind == .title && $0.state == .done }.map { LatexPlain.toPlain(doc.restore($0.translation ?? "")) }
        outcome.abstractZh = Self.extractAbstract(doc.render(translated: true).text)
        progress(PipelineProgress(stage: "完成", fraction: 1, done: doc.doneCount, total: doc.units.count, failed: outcome.failed))
        log("完成：共 \(outcome.total) 段，失败 \(outcome.failed)，回退 \(outcome.reverted)")
        return outcome
    }

    /// 只重新编译（不重新翻译），例如修改了字体设置后
    public func rebuildOnly() async throws -> PipelineOutcome {
        let project = try LatexProject.detect(root: files.sourceDir)
        guard var doc = try? JSONDecoder().decode(SegmentedDocument.self, from: Data(contentsOf: files.segments)) else {
            throw PipelineError.aborted("还没有翻译结果")
        }
        // 回退过的单元重新尝试
        for k in doc.units.indices where doc.units[k].state == .reverted && doc.units[k].translation != nil { doc.units[k].state = .done }
        var outcome = PipelineOutcome()
        let (engine, baseErrors) = try await baseline(doc, project: project)
        guard let engine else {
            throw PipelineError.aborted(cjkProblems.isEmpty ? "当前 TeX 环境无法编译这篇论文" : "中文排版环境有问题：" + cjkProblems.joined(separator: "；"))
        }
        let r = try await build(&doc, project: project, engine: engine, baselineErrors: baseErrors, fractionRange: 0.1...0.98)
        if let pdf = r?.pdf {
            try? FileManager.default.copyReplacing(pdf, to: files.translatedPDF)
            outcome.pdf = files.translatedPDF
            outcome.engine = engine
        }
        outcome.message = cjkProblems.last
        try save(doc)
        BilingualExporter.export(doc, to: files.bilingual, sourceDir: files.sourceDir, buildDir: buildMainDir(project))
        outcome.total = doc.units.count
        outcome.failed = doc.units.filter { $0.state == .failed }.count
        outcome.reverted = doc.units.filter { $0.state == .reverted }.count
        return outcome
    }

    static func extractAbstract(_ tex: String) -> String? {
        guard let a = tex.range(of: "\\begin{abstract}"), let b = tex.range(of: "\\end{abstract}", range: a.upperBound..<tex.endIndex) else { return nil }
        let inner = String(tex[a.upperBound..<b.lowerBound])
        let plain = LatexPlain.toPlain(inner)
        return plain.isEmpty ? nil : plain
    }
}
