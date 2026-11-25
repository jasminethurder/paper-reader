import Foundation
import PDFKit

/// 导入本地文件（未发表的论文、自己的草稿等）：
/// - PDF：直接导入（无源码，翻译为逐段双语）
/// - LaTeX 工程：文件夹 / .zip（如 Overleaf 下载）/ .tar.gz / .tgz / 单个 .tex
///   会复制源码、读取标题作者摘要、必要时编译出原文 PDF，之后可完整翻译成中文 PDF。
public enum LocalImporter {
    public enum Item: Sendable {
        case pdf(URL)
        case latex(root: URL, pdf: URL?, singleTex: URL?)
        case unsupported(URL, String)
    }

    public static let archiveExtensions: Set<String> = ["zip", "gz", "tgz", "tar", "bz2", "xz"]
    static let projectExtensions: Set<String> = [
        "tex", "ltx", "sty", "cls", "bst", "bib", "bbl", "clo", "cfg", "def", "fd", "dtx", "ins",
        "png", "jpg", "jpeg", "gif", "pdf", "eps", "ps", "svg", "tikz", "pgf", "dat", "csv", "tsv", "txt",
        "mp", "otf", "ttf", "lua", "map", "enc", "tfm", "pfb", "vf", "inc", "input", "table", "data",
    ]
    static let skippedDirs: Set<String> = [".git", ".svn", "node_modules", "__MACOSX", ".idea", ".vscode", ".DS_Store"]
    static let maxFileSize: Int = 80 << 20
    static let maxTotalSize: Int = 600 << 20

    /// 判断拖入的文件属于哪一类（压缩包会先解压到 workDir）
    public static func analyze(_ url: URL, workDir: URL) async throws -> Item {
        let fm = FileManager.default
        if fm.isDirectory(url) { return analyzeDirectory(url) }
        let ext = url.pathExtension.lowercased()
        let name = url.lastPathComponent.lowercased()
        if ext == "pdf" { return .pdf(url) }
        if ext == "tex" || ext == "ltx" { return .latex(root: url.deletingLastPathComponent(), pdf: siblingPDF(for: url), singleTex: url) }
        if archiveExtensions.contains(ext) || name.hasSuffix(".tar.gz") || name.hasSuffix(".tar.bz2") {
            let dest = workDir.appendingPathComponent("extract-" + UUID().uuidString.prefix(8), isDirectory: true)
            try fm.ensureDirectory(dest)
            if ext == "zip" {
                let r = try await ProcessRunner.run("/usr/bin/ditto", ["-x", "-k", url.path, dest.path], timeout: 300)
                guard r.succeeded else { throw PipelineError.aborted("解压失败：\(r.stderr.prefix(200))") }
            } else {
                let r = try await ProcessRunner.run("/usr/bin/tar", ["-xf", url.path, "-C", dest.path], timeout: 300)
                if !r.succeeded {
                    // 可能是单个 gzip 压缩的 tex（arXiv e-print 格式）
                    let kind = try await ArxivClient.extractSource(url, into: dest)
                    if kind == .unavailable || kind == .pdfOnly { throw PipelineError.aborted("无法识别的压缩包") }
                }
            }
            ArxivClient.sanitize(dest)
            // 只有一个顶层文件夹时进入它
            var root = dest
            let entries = (try? fm.contentsOfDirectory(at: dest, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]))?.filter { $0.lastPathComponent != "__MACOSX" } ?? []
            if entries.count == 1, fm.isDirectory(entries[0]) { root = entries[0] }
            return analyzeDirectory(root)
        }
        return .unsupported(url, "不支持的文件类型：.\(ext)")
    }

    static func analyzeDirectory(_ dir: URL) -> Item {
        let texFiles = FileManager.default.allFiles(under: dir).filter { ["tex", "ltx"].contains($0.pathExtension.lowercased()) && !$0.pathComponents.contains("__MACOSX") }
        let hasMain = texFiles.contains { f in
            guard let s = TextFile.read(f) else { return false }
            return s.contains("\\documentclass") && s.contains("\\begin{document}")
        }
        if hasMain {
            var pdf: URL? = nil
            if let project = try? LatexProject.detect(root: dir) { pdf = siblingPDF(for: project.mainFile) }
            return .latex(root: dir, pdf: pdf, singleTex: nil)
        }
        let pdfs = FileManager.default.allFiles(under: dir).filter { $0.pathExtension.lowercased() == "pdf" }
        if pdfs.count == 1 { return .pdf(pdfs[0]) }
        return .unsupported(dir, texFiles.isEmpty ? "文件夹中没有找到 LaTeX 主文件或 PDF" : "没有找到包含 \\documentclass 的主 .tex 文件")
    }

    /// 与主 tex 同名的 PDF（例如 main.tex → main.pdf）
    static func siblingPDF(for tex: URL) -> URL? {
        let pdf = tex.deletingPathExtension().appendingPathExtension("pdf")
        return FileManager.default.fileExists(atPath: pdf.path) ? pdf : nil
    }

    /// 复制 LaTeX 工程到论文目录（只复制编译相关的文件）
    public static func copyProject(from root: URL, singleTex: URL?, to dest: URL) throws {
        let fm = FileManager.default
        if fm.fileExists(atPath: dest.path) { try fm.removeItem(at: dest) }
        try fm.ensureDirectory(dest)
        var total = 0
        func copy(_ src: URL, rel: String) throws {
            let size = (try? src.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            guard size <= maxFileSize, total + size <= maxTotalSize else { return }
            let target = dest.appendingPathComponent(rel)
            try fm.ensureDirectory(target.deletingLastPathComponent())
            if !fm.fileExists(atPath: target.path) { try fm.copyItem(at: src, to: target) }
            total += size
        }
        if let tex = singleTex {
            // 单个 .tex：只复制同一文件夹中的相关文件，以及 tex 中提到的子文件夹（如 figures/、sections/）
            let content = TextFile.read(tex) ?? ""
            let items = (try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])) ?? []
            for it in items {
                if fm.isDirectory(it) {
                    let name = it.lastPathComponent
                    guard content.contains(name + "/") || content.contains("{" + name + "}") else { continue }
                    for f in fm.allFiles(under: it) where projectExtensions.contains(f.pathExtension.lowercased()) {
                        try copy(f, rel: f.relativePath(from: root))
                    }
                } else if projectExtensions.contains(it.pathExtension.lowercased()) && (it.pathExtension.lowercased() != "pdf" || content.contains(it.deletingPathExtension().lastPathComponent)) {
                    try copy(it, rel: it.lastPathComponent)
                }
            }
            try copy(tex, rel: tex.lastPathComponent)
            return
        }
        guard let e = fm.enumerator(at: root, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey], options: [.skipsHiddenFiles]) else { return }
        for case let f as URL in e {
            if skippedDirs.contains(f.lastPathComponent) { e.skipDescendants(); continue }
            if (try? f.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true { continue }
            if fm.isDirectory(f) { continue }
            guard projectExtensions.contains(f.pathExtension.lowercased()) else { continue }
            try copy(f, rel: f.relativePath(from: root))
        }
    }

    public struct Metadata: Sendable {
        public var title: String
        public var authors: [String]
        public var abstract: String
        /// 解析结果不完整，建议用 AI 从 PDF 再识别一次
        public var needsReview: Bool { title.isEmpty || authors.isEmpty || abstract.count < 40 || authors.contains { $0.contains("\\") || $0.contains("$") } }
    }

    /// 从 LaTeX 源码读取标题、作者、摘要
    public static func metadata(project: LatexProject) -> Metadata {
        let text = (try? project.flatten()) ?? ""
        let sc = LatexScanner(text)
        func argument(of commands: [String]) -> String? {
            for cmd in commands {
                let tag = Array("\\\(cmd)".utf8)
                var i = 0
                while let pos = sc.indexOf(tag, from: i) {
                    let after = pos + tag.count
                    if after < sc.n, LatexScanner.isLetter(sc.b[after]) { i = after; continue }
                    var k = sc.skipSpaces(after)
                    if k < sc.n, sc.b[k] == LatexScanner.lbrack, let e = sc.matchingBracket(k) { k = sc.skipSpaces(e + 1) }
                    if k < sc.n, sc.b[k] == LatexScanner.lbrace, let e = sc.matchingBrace(k) { return sc.string((k + 1)..<e) }
                    i = after
                }
            }
            return nil
        }
        let title = argument(of: ["title", "icmltitle"]).map { LatexPlain.toPlain(stripThanks($0)) } ?? ""
        var authors: [String] = []
        // ICML 等模板：\icmlauthor{姓名}{单位}
        let icml = try! NSRegularExpression(pattern: #"\\icmlauthor\{([^}]+)\}"#)
        let ns = text as NSString
        authors = icml.matches(in: text, range: NSRange(location: 0, length: ns.length)).map { LatexPlain.toPlain(ns.substring(with: $0.range(at: 1))) }
        if authors.isEmpty, let a = argument(of: ["author"]) {
            var s = stripThanks(a)
            // 去掉上标、图标、链接、排版命令
            for pattern in [#"\$[^$]*\$"#, #"\\includegraphics(\[[^\]]*\])?\{[^}]*\}"#, #"\\href\{[^}]*\}\{[^}]*\}"#, #"\\url\{[^}]*\}"#,
                            #"\\textsuperscript\{[^}]*\}"#, #"\\(raisebox|hspace|vspace)\{[^}]*\}"#, #"\\(quad|qquad|normalsize|small|large|Large|footnotesize|bfseries|centering)\b"#] {
                s = s.replacingOccurrences(of: pattern, with: " ", options: .regularExpression)
            }
            s = s.replacingOccurrences(of: #"\\(and|AND|And)\b"#, with: "\n", options: .regularExpression)
            s = s.replacingOccurrences(of: #"\\\\(\[[^\]]*\])?"#, with: "\n", options: .regularExpression)
            let lines = s.components(separatedBy: "\n").map { LatexPlain.toPlain($0) }.filter { !$0.isEmpty }
            // 取看起来像人名的行（排除单位、邮箱）
            for l in lines {
                let parts = l.components(separatedBy: CharacterSet(charactersIn: ",;")).map { $0.trimmingCharacters(in: .whitespaces) }
                for p in parts where !p.isEmpty && !p.contains("@") && !p.contains("/") && !p.lowercased().contains("http") && p.split(separator: " ").count <= 5
                    && p.filter(\.isLetter).count >= 3
                    && p.range(of: #"(?i)univ|institut|lab|depart|school|college|inc\.|corp|research|academy|code|demo|github|project page|correspond|equal contribution"#, options: .regularExpression) == nil {
                    authors.append(p.trimmingCharacters(in: CharacterSet.decimalDigits.union(.punctuationCharacters).union(.whitespaces)))
                }
            }
            authors = authors.filter { $0.count >= 2 }
        }
        var abstract = ""
        if let a = text.range(of: "\\begin{abstract}"), let b = text.range(of: "\\end{abstract}", range: a.upperBound..<text.endIndex) {
            abstract = LatexPlain.toPlain(String(text[a.upperBound..<b.lowerBound]))
        } else if let a = argument(of: ["abstract"]) {
            abstract = LatexPlain.toPlain(a)
        }
        return Metadata(title: title, authors: Array(authors.prefix(30)), abstract: abstract)
    }

    static func stripThanks(_ s: String) -> String {
        var out = s
        for cmd in ["thanks", "footnote", "footnotemark", "email", "affiliation", "inst", "orcidlink"] {
            while let r = out.range(of: "\\" + cmd + "{") {
                let tail = out[r.lowerBound...]
                let sc = LatexScanner(String(tail))
                let open = ("\\" + cmd).utf8.count
                if let e = sc.matchingBrace(open) {
                    let endIdx = out.utf8.index(r.lowerBound, offsetBy: e + 1)
                    out.removeSubrange(r.lowerBound..<endIdx)
                } else { break }
            }
        }
        return out
    }

    /// 编译原文 PDF（没有附带 PDF 时）
    public static func compileOriginal(files: PaperFiles, project: LatexProject, progress: (@Sendable (String) -> Void)? = nil) async -> (URL?, String) {
        let tc = TeXToolchain.detect()
        guard tc.hasAny else { return (nil, "未检测到 TeX，无法生成原文 PDF") }
        let buildDir = files.dir.appendingPathComponent("build_orig", isDirectory: true)
        let fm = FileManager.default
        defer { try? fm.removeItem(at: buildDir) }
        var order: [TeXEngine] = []
        let hint = (project.compilerHint ?? "").lowercased()
        if hint.contains("xelatex") || hint.contains("lualatex") { order = [.xelatex, .pdflatex, .tectonic] } else { order = [.pdflatex, .xelatex, .tectonic] }
        // 源码里有中文时优先 XeLaTeX
        if let s = TextFile.read(project.mainFile), s.range(of: #"\p{Han}"#, options: .regularExpression) != nil || s.contains("ctex") || s.contains("xeCJK") {
            order = [.xelatex, .tectonic, .pdflatex]
        }
        order = order.filter { tc.available.contains($0) }
        var lastLog = ""
        for engine in order {
            progress?("编译原文 PDF（\(engine.rawValue)）")
            try? fm.removeItem(at: buildDir)
            do { try fm.copyItem(at: files.sourceDir, to: buildDir) } catch { return (nil, error.localizedDescription) }
            let mainDir = buildDir.appendingPathComponent(project.mainFile.relativePath(from: files.sourceDir)).deletingLastPathComponent()
            let r = await LatexCompiler.compile(dir: mainDir, mainName: project.mainName, engine: engine, toolchain: tc, hadBbl: project.hasBbl)
            lastLog = r.log
            if let pdf = r.pdf {
                try? fm.copyReplacing(pdf, to: files.originalPDF)
                return (files.originalPDF, "")
            }
        }
        try? fm.ensureDirectory(files.logsDir)
        try? lastLog.write(to: files.logsDir.appendingPathComponent("original-compile.log"), atomically: true, encoding: .utf8)
        return (nil, "原文编译失败（日志见 logs/original-compile.log）")
    }

    /// 从 PDF 前两页取文字（用于 AI 识别论文信息）
    public static func pdfHead(_ url: URL, maxChars: Int = 6000) -> String {
        guard let doc = PDFDocument(url: url) else { return "" }
        var s = ""
        for i in 0..<min(2, doc.pageCount) { s += (doc.page(at: i)?.string ?? "") + "\n" }
        return String(s.prefix(maxChars))
    }
}
