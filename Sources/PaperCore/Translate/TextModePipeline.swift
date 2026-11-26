import Foundation
import PDFKit

/// 论文全文（供 AI 总结/问答使用）
public enum PaperText {
    public static let maxChars = 200_000

    /// 优先使用 LaTeX 源码正文，否则从 PDF 提取文本。结果缓存在 fulltext.txt
    public static func fullText(files: PaperFiles) -> String {
        if let s = TextFile.read(files.fulltext), s.count > 200 { return String(s.prefix(maxChars)) }
        var text = ""
        if let project = try? LatexProject.detect(root: files.sourceDir), let flat = try? project.flatten() {
            let sc = LatexScanner(flat)
            if let bd = sc.findBeginDocument() {
                // 去掉参考文献环境，节省上下文
                var body = sc.string(bd..<sc.n)
                if let a = body.range(of: "\\begin{thebibliography}"), let b = body.range(of: "\\end{thebibliography}") , a.lowerBound < b.upperBound {
                    body.replaceSubrange(a.lowerBound..<b.upperBound, with: "[参考文献已省略]")
                }
                text = body
            } else {
                text = flat
            }
        }
        if text.count < 500 { text = pdfText(files.originalPDF) }
        if !text.isEmpty { try? TextFile.write(text, to: files.fulltext) }
        return String(text.prefix(maxChars))
    }

    public static func pdfText(_ url: URL, maxPages: Int = 80) -> String {
        guard let doc = PDFDocument(url: url) else { return "" }
        var parts: [String] = []
        for i in 0..<min(doc.pageCount, maxPages) {
            if let s = doc.page(at: i)?.string { parts.append("[第 \(i + 1) 页]\n" + s) }
        }
        return parts.joined(separator: "\n\n")
    }

    /// 把 PDF 文本切成段落（启发式）
    public static func pdfParagraphs(_ url: URL, maxPages: Int = 120) -> [String] {
        guard let doc = PDFDocument(url: url) else { return [] }
        var paragraphs: [String] = []
        for i in 0..<min(doc.pageCount, maxPages) {
            guard let s = doc.page(at: i)?.string else { continue }
            var cur = ""
            let lines = s.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }
            for line in lines {
                if line.isEmpty {
                    if cur.count > 40 { paragraphs.append(cur); cur = "" }
                    continue
                }
                if cur.isEmpty { cur = line }
                else if cur.hasSuffix("-") { cur = String(cur.dropLast()) + line }
                else { cur += " " + line }
                let endsSentence = line.hasSuffix(".") || line.hasSuffix(":") || line.hasSuffix("?")
                if (endsSentence && cur.count > 500) || cur.count > 1400 {
                    paragraphs.append(cur); cur = ""
                }
            }
            if !cur.isEmpty {
                if cur.count < 20, let last = paragraphs.popLast() { paragraphs.append(last + " " + cur) } else { paragraphs.append(cur) }
            }
        }
        return paragraphs.filter { $0.trimmingCharacters(in: .whitespaces).count > 3 }
    }
}

/// 无 LaTeX 源码时的翻译：从 PDF 提取段落，生成双语对照
public final class TextModePipeline: @unchecked Sendable {
    let files: PaperFiles
    let ctx: PaperContext
    var config: PipelineConfig
    let makeTranslator: @Sendable ([GlossaryEntry]) -> UnitTranslator
    let progress: @Sendable (PipelineProgress) -> Void

    public init(files: PaperFiles, ctx: PaperContext, config: PipelineConfig,
                makeTranslator: @escaping @Sendable ([GlossaryEntry]) -> UnitTranslator,
                progress: @escaping @Sendable (PipelineProgress) -> Void) {
        self.files = files
        self.ctx = ctx
        self.config = config
        self.makeTranslator = makeTranslator
        self.progress = progress
    }

    public func run() async throws -> PipelineOutcome {
        progress(PipelineProgress(stage: "提取 PDF 文本", fraction: 0.03))
        let paragraphs = PaperText.pdfParagraphs(files.originalPDF)
        guard !paragraphs.isEmpty else { throw PipelineError.aborted("无法从 PDF 中提取文本（可能是扫描版）") }
        var units: [TransUnit] = []
        var template = ""
        for (k, p) in paragraphs.enumerated() {
            let id = k + 1
            units.append(TransUnit(id: id, kind: .paragraph, source: p, translation: nil, state: .pending, hash: StableHash.hex(p)))
            template += Marker.unit(id) + "\n\n"
        }
        var doc = SegmentedDocument(mainName: "", template: template, placeholders: [:], units: units)
        // 断点续翻
        if !config.retranslateAll, let old = try? JSONDecoder().decode(SegmentedDocument.self, from: Data(contentsOf: files.segments)), old.mainName.isEmpty {
            var bySource: [String: TransUnit] = [:]
            for u in old.units where u.state == .done { bySource[u.source] = u }
            for k in doc.units.indices { if let o = bySource[doc.units[k].source] { doc.units[k].translation = o.translation; doc.units[k].state = .done } }
        }
        var cfg = config
        cfg.plainText = true
        let pipeline = TranslationPipeline(files: files, ctx: ctx, config: cfg, makeTranslator: makeTranslator, progress: progress)
        // 与 LaTeX 模式一样先提取术语表，保证全文译名统一
        progress(PipelineProgress(stage: "提取术语表", fraction: 0.04))
        let glossary = await pipeline.loadOrBuildGlossary(doc: doc)
        try Task.checkCancellation()
        try await pipeline.translate(&doc, glossary: glossary, fractionRange: 0.06...0.97)
        try pipeline.save(doc)
        // 导出双语 JSON（纯文本模式）
        let blocks = doc.units.map { BilingualExporter.Block(t: "u", id: $0.id, kind: "plain", en: $0.source, zh: $0.state == .done ? $0.translation : nil, state: $0.state.rawValue, key: "u\($0.id)") }
        var payload = BilingualExporter.Payload(blocks: blocks, macros: [:], images: [:], baseURL: files.dir.absoluteString)
        payload.plain = true
        if let data = try? JSONEncoder().encode(payload) { try? data.write(to: files.bilingual, options: .atomic) }
        var outcome = PipelineOutcome()
        outcome.total = doc.units.count
        outcome.failed = doc.units.filter { $0.state == .failed }.count
        outcome.message = "这篇论文没有 LaTeX 源码，已生成逐段双语对照（不含排版后的中文 PDF）。"
        progress(PipelineProgress(stage: "完成", fraction: 1, done: doc.doneCount, total: doc.units.count, failed: outcome.failed))
        return outcome
    }
}
