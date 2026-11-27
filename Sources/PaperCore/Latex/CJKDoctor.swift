import Foundation
import PDFKit

/// 中文排版环境检查：
/// 1. 检查所需宏包（ctex / xeCJK / fontspec，或 CJKutf8 + 文鼎字体）是否安装；
/// 2. 用实际的引擎和字体编译一小段中文样张，从日志中找“缺字”（显示为方块）和“找不到字体”；
/// 3. 字体有问题时按候选列表逐个替换，最后退回 TeX 自带的 Fandol 字体。
public enum CJKDoctor {
    public struct Probe: Sendable {
        public var engine: TeXEngine
        public var fonts: CJKFontSet
        public var compiled = false
        public var missingChars: [String] = []      // 例如 “粗(U+7C97) ← lmsans10-bold”
        public var fontsNotFound: [String] = []
        public var missingFiles: [String] = []      // 缺少的 .sty / 字体度量文件
        public var otherErrors: [String] = []
        public var pdf: URL?
        public var log = ""

        public var ok: Bool { compiled && missingChars.isEmpty && fontsNotFound.isEmpty && missingFiles.isEmpty }

        public var summary: String {
            if ok { return "正常" }
            var parts: [String] = []
            if !missingFiles.isEmpty { parts.append("缺少 " + missingFiles.prefix(4).joined(separator: "、")) }
            if !fontsNotFound.isEmpty { parts.append("找不到字体 " + fontsNotFound.prefix(4).joined(separator: "、")) }
            if !missingChars.isEmpty { parts.append("\(missingChars.count) 处缺字（会显示为方块），如 " + missingChars.prefix(2).joined(separator: "；")) }
            if !compiled { parts.append("样张编译失败" + (otherErrors.first.map { "：\($0.prefix(120))" } ?? "")) }
            return parts.joined(separator: "；")
        }
    }

    public struct PackageStatus: Sendable, Identifiable {
        public var id: String { file }
        public var file: String
        public var found: Bool
        public var purpose: String
    }

    public struct Report: Sendable {
        public var toolchain: TeXToolchain
        public var packages: [TeXEngine: [PackageStatus]] = [:]
        public var probes: [TeXEngine: Probe] = [:]
        public var usable: [TeXEngine: CJKFontSet] = [:]
        public var checkedAt = Date()

        /// 推荐使用的引擎与字体
        public var best: (TeXEngine, CJKFontSet)? {
            for e in [TeXEngine.xelatex, .tectonic, .pdflatex] { if let f = usable[e] { return (e, f) } }
            return nil
        }
        public var ok: Bool { best != nil }
    }

    static let probeCache = LockedBox<[String: Probe]>([:])

    static func cacheKey(_ e: TeXEngine, _ f: CJKFontSet, _ tc: TeXToolchain) -> String {
        "\(e.rawValue)|\(f.main)|\(f.mainBold ?? "")|\(f.italic ?? "")|\(f.sans)|\(f.sansBold ?? "")|\(f.mono)|\(tc.xelatex ?? "")|\(tc.pdflatex ?? "")|\(tc.tectonic ?? "")"
    }

    // MARK: 宏包

    public static func requiredFiles(_ engine: TeXEngine) -> [(String, String)] {
        switch engine {
        case .xelatex: return [("ctex.sty", "中文支持宏包 ctex"), ("xeCJK.sty", "XeLaTeX 中文排版 xeCJK"), ("fontspec.sty", "字体选择 fontspec"), ("FandolSong-Regular.otf", "TeX 自带中文字体 Fandol（兜底）")]
        case .pdflatex: return [("CJKutf8.sty", "CJK 宏包"), ("c70gbsn.fd", "文鼎宋体 gbsn（arphic）"), ("gbsnu4e.tfm", "gbsn 字体度量")]
        case .tectonic: return []
        }
    }

    public static func checkPackages(_ engine: TeXEngine, toolchain: TeXToolchain) async -> [PackageStatus] {
        let req = requiredFiles(engine)
        guard !req.isEmpty, let kpse = kpsewhich(toolchain) else { return req.map { PackageStatus(file: $0.0, found: false, purpose: $0.1) } }
        var out: [PackageStatus] = []
        for (file, purpose) in req {
            let r = try? await ProcessRunner.run(kpse, [file], timeout: 30)
            let found = (r?.stdout.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false)
            out.append(PackageStatus(file: file, found: found, purpose: purpose))
        }
        return out
    }

    static func kpsewhich(_ tc: TeXToolchain) -> String? {
        if let p = ShellEnvironment.shared.which("kpsewhich") { return p }
        for exe in [tc.xelatex, tc.pdflatex].compactMap({ $0 }) {
            let k = URL(fileURLWithPath: exe).deletingLastPathComponent().appendingPathComponent("kpsewhich").path
            if FileManager.default.isExecutableFile(atPath: k) { return k }
        }
        return nil
    }

    // MARK: 样张

    static let sampleBody = """
    中文排版测试：柏拉图表征假说，宋体正文。\\textbf{粗体中文}，\\emph{强调中文（楷体）}，\\textsf{标题中文 \\textbf{粗黑体}}，\\texttt{等宽中文}。
    “引号”、标点。123 ABC $x^2$。

    """

    public static func probe(engine: TeXEngine, fonts: CJKFontSet, toolchain: TeXToolchain, useCache: Bool = true) async -> Probe {
        let key = cacheKey(engine, fonts, toolchain)
        if useCache, let p = probeCache.with({ $0[key] }) { return p }
        var result = Probe(engine: engine, fonts: fonts)
        // 用稳定哈希命名：hashValue 每次启动都不同，会让探测目录越积越多
        let dir = AppPaths.supportDirectory.appendingPathComponent("cjk-probe/\(engine.rawValue)-\(StableHash.hex(key, bytes: 8))", isDirectory: true)
        try? FileManager.default.removeItem(at: dir)
        try? FileManager.default.ensureDirectory(dir)
        let doc = "\\documentclass{article}\n\\usepackage[T1]{fontenc}\n\\begin{document}\n\(sampleBody)\\end{document}\n"
        let tex = LatexInjector.inject(doc, engine: engine, options: TypesetOptions(fonts: fonts))
        try? TextFile.write(tex, to: dir.appendingPathComponent("probe.tex"))
        let r = await LatexCompiler.compileOnce(dir: dir, mainName: "probe.tex", engine: engine, toolchain: toolchain, timeout: engine == .tectonic ? 600 : 120)
        result.log = r.log
        result.compiled = r.pdf != nil
        result.pdf = r.pdf
        analyze(r.log, into: &result)
        // XeLaTeX：再从 PDF 中取回文字，确认中文确实排出来了
        if engine != .pdflatex, result.compiled, let pdf = r.pdf, let text = PDFDocument(url: pdf)?.string {
            if !text.contains("柏拉图") && result.missingChars.isEmpty { result.missingChars.append("样张中提取不到中文文字") }
        }
        probeCache.with { $0[key] = result }
        return result
    }

    static func analyze(_ log: String, into p: inout Probe) {
        let ns = log as NSString
        let all = NSRange(location: 0, length: ns.length)
        // 缺字：Missing character: There is no 粗 (U+7C97) in font [lmsans10-bold]:...!
        let mc = try! NSRegularExpression(pattern: #"Missing character: There is no (.+?) \(U\+([0-9A-Fa-f]+)\) in font ([^!\n]+)"#)
        var seen = Set<String>()
        for m in mc.matches(in: log, range: all) {
            let code = Int(ns.substring(with: m.range(at: 2)), radix: 16) ?? 0
            let isCJK = (0x3000...0x303F).contains(code) || (0x4E00...0x9FFF).contains(code) || (0xFF00...0xFFEF).contains(code) || (0x2010...0x201F).contains(code)
            guard isCJK else { continue }
            let font = ns.substring(with: m.range(at: 3)).components(separatedBy: ":").first ?? ""
            let item = "\(ns.substring(with: m.range(at: 1)))(U+\(ns.substring(with: m.range(at: 2)))) ← \(font)"
            if seen.insert(font).inserted || p.missingChars.count < 6 { p.missingChars.append(item) }
        }
        // 找不到字体（fontspec）
        let fnf = try! NSRegularExpression(pattern: #"The font "([^"]+)" cannot be found"#)
        p.fontsNotFound = Array(Set(fnf.matches(in: log, range: all).map { ns.substring(with: $0.range(at: 1)) })).sorted()
        // 缺少文件
        let missing = try! NSRegularExpression(pattern: #"File `([^']+)' not found"#)
        var files = Set(missing.matches(in: log, range: all).map { ns.substring(with: $0.range(at: 1)) })
        let tfm = try! NSRegularExpression(pattern: #"=([a-z0-9]+) at [0-9.]+pt not loadable: Metric \(TFM\) file not found"#)
        for m in tfm.matches(in: log, range: all) { files.insert(ns.substring(with: m.range(at: 1)) + ".tfm") }
        p.missingFiles = files.sorted()
        let errs = log.components(separatedBy: "\n").filter { $0.hasPrefix("! ") || $0.contains(".tex:") && $0.contains("Error") }
        p.otherErrors = Array(errs.prefix(5))
    }

    /// 为 XeLaTeX / Tectonic 找到一组能正常显示中文的字体
    public static func resolveFonts(preferred: CJKFontSet, engine: TeXEngine, toolchain: TeXToolchain) async -> (CJKFontSet?, Probe) {
        if engine == .pdflatex {
            let p = await probe(engine: .pdflatex, fonts: preferred, toolchain: toolchain)
            return (p.ok ? preferred : nil, p)
        }
        var fonts = preferred
        var bad = Set<String>()
        var last = await probe(engine: engine, fonts: fonts, toolchain: toolchain)
        var attempts = 0
        while !last.ok && attempts < 4 {
            attempts += 1
            // 缺宏包：换字体也没用
            if last.missingFiles.contains(where: { $0.hasSuffix(".sty") }) { return (nil, last) }
            if fonts.isFandol { break }
            bad.formUnion(last.fontsNotFound)
            // 若只有缺字而没有报找不到字体，说明某个字体虽能加载但缺少中文字形：直接改用全宋体
            if last.fontsNotFound.isEmpty {
                if !bad.contains("__safe__") {
                    bad.insert("__safe__")
                    fonts = safeSet(available: CJKFontSet.availableFamilies()) ?? CJKFontSet.fandol
                } else {
                    fonts = CJKFontSet.fandol
                }
            } else {
                fonts = replace(fonts, bad: bad) ?? CJKFontSet.fandol
            }
            last = await probe(engine: engine, fonts: fonts, toolchain: toolchain)
        }
        if !last.ok && !fonts.isFandol {
            fonts = CJKFontSet.fandol
            last = await probe(engine: engine, fonts: fonts, toolchain: toolchain)
        }
        return (last.ok ? fonts : nil, last)
    }

    /// 用候选字体替换找不到的字体
    static func replace(_ f: CJKFontSet, bad: Set<String>) -> CJKFontSet? {
        let fams = CJKFontSet.availableFamilies()
        func pick(_ current: String?, _ candidates: [String]) -> String? {
            if let c = current, !bad.contains(c) { return c }
            return candidates.first { fams.contains($0) && !bad.contains($0) }
        }
        guard let main = pick(f.main, CJKFontSet.candidatesMain) else { return nil }
        let sans = pick(f.sans, CJKFontSet.candidatesSans) ?? main
        let italicOK = f.italic.map { !bad.contains($0) } ?? true
        let italic = italicOK ? f.italic : CJKFontSet.candidatesItalic.first { fams.contains($0) && !bad.contains($0) }
        let mono = pick(f.mono, ["STHeiti", "Heiti SC", "PingFang SC", "Songti SC"]) ?? sans
        var out = CJKFontSet(main: main, mainBold: nil, italic: italic, sans: sans, sansBold: nil, mono: mono)
        if main == "Songti SC" && f.mainBold == "Songti SC Bold" && !bad.contains("Songti SC Bold") { out.mainBold = "Songti SC Bold" }
        if sans == f.sans, let sb = f.sansBold, !bad.contains(sb) { out.sansBold = sb }
        if bad.contains(f.mainBold ?? "") { out.mainBold = nil }
        return out
    }

    /// 只用 macOS 自带、最稳妥的宋体
    static func safeSet(available fams: Set<String>) -> CJKFontSet? {
        for name in ["Songti SC", "STSong", "STHeiti", "Heiti SC"] where fams.contains(name) {
            return CJKFontSet(main: name, mainBold: name == "Songti SC" ? "Songti SC Bold" : nil, italic: nil, sans: name, sansBold: nil, mono: name)
        }
        return nil
    }

    // MARK: 完整检查

    public static func runFullCheck(preferred: CJKFontSet, toolchain: TeXToolchain? = nil, useCache: Bool = true) async -> Report {
        let tc = toolchain ?? TeXToolchain.detect()
        var report = Report(toolchain: tc)
        if !useCache {
            probeCache.with { $0.removeAll() }
            try? FileManager.default.removeItem(at: AppPaths.supportDirectory.appendingPathComponent("cjk-probe"))
        }
        for engine in tc.available {
            report.packages[engine] = await checkPackages(engine, toolchain: tc)
            let (fonts, probe) = await resolveFonts(preferred: preferred, engine: engine, toolchain: tc)
            report.probes[engine] = probe
            if let fonts { report.usable[engine] = fonts }
        }
        return report
    }

    /// 编译日志中的中文缺字数量（用于检查最终生成的中文 PDF）
    public static func missingCJKCount(in log: String) -> Int {
        var p = Probe(engine: .xelatex, fonts: .fandol)
        analyze(log, into: &p)
        return p.missingChars.count
    }

    /// 注入的中文字体名（用来从日志里认出“中文字体加载失败”）
    static func cjkFontNames(_ f: CJKFontSet) -> [String] {
        if f.isFandol { return ["FandolSong", "FandolHei", "FandolKai", "FandolFang"] }
        return [f.main, f.mainBold, f.italic, f.sans, f.sansBold, f.mono].compactMap { $0 }.filter { !$0.isEmpty }
    }

    /// 日志里的字体写法（“Songti SC”“[Songti SC.otf]/OT”“Kaiti SC/B/OT:script=hani”）是注入的中文字体时，返回字体名
    static func cjkFontName(_ spec: String, _ names: [String]) -> String? {
        var s = spec
        if s.hasPrefix("[") { s.removeFirst() }
        if let cut = s.firstIndex(where: { $0 == "]" || $0 == "/" || $0 == ":" }) { s = String(s[..<cut]) }
        for ext in [".otf", ".ttf", ".ttc"] where s.lowercased().hasSuffix(ext) { s = String(s.dropLast(ext.count)) }
        return names.contains { s == $0 || ($0.hasPrefix("Fandol") && s.hasPrefix($0)) } ? s : nil
    }

    /// 编译日志中加载失败的中文字体（找不到字体、某个字号载入失败）
    public static func failedCJKFonts(in log: String, fonts: CJKFontSet) -> [String] {
        let names = cjkFontNames(fonts)
        // TeX 日志每 79 个字符硬换行，先拼回去
        let flat = log.replacingOccurrences(of: "\n", with: "")
        let ns = flat as NSString
        let all = NSRange(location: 0, length: ns.length)
        var out = Set<String>()
        let notFound = try! NSRegularExpression(pattern: #"The font "([^"]+)" cannot be found"#)
        let notLoadable = try! NSRegularExpression(pattern: #"Font \S+="([^"]+)" at [0-9.]+pt not loadable"#)
        for re in [notFound, notLoadable] {
            for m in re.matches(in: flat, range: all) {
                if let name = cjkFontName(ns.substring(with: m.range(at: 1)), names) { out.insert(name) }
            }
        }
        return out.sorted()
    }

    /// 这条编译错误是不是中文字体加载失败（这类错误与译文内容无关，不能据此回退译文）
    public static func isFontLoadError(_ message: String, fonts: CJKFontSet) -> Bool {
        let flat = message.replacingOccurrences(of: "\n", with: "")
        guard flat.contains("not loadable") || flat.contains("cannot be found") else { return false }
        return !failedCJKFonts(in: flat, fonts: fonts).isEmpty
    }

    /// 修复建议
    public static func fixHint(_ report: Report) -> String {
        let tc = report.toolchain
        if !tc.hasAny {
            return "没有检测到 TeX。推荐安装 MacTeX：brew install --cask mactex-no-gui，或在设置中一键安装 Tectonic。"
        }
        var hints: [String] = []
        if let pk = report.packages[.xelatex], pk.contains(where: { !$0.found }) {
            hints.append("XeLaTeX 缺少中文宏包。如果装的是 BasicTeX，请在终端运行：sudo tlmgr update --self && sudo tlmgr install ctex xecjk fontspec fandol zhnumber")
        }
        if let pk = report.packages[.pdflatex], pk.contains(where: { !$0.found }) {
            hints.append("pdfLaTeX 中文后备方案缺少 CJK / 文鼎字体：sudo tlmgr install cjk arphic（或改用 XeLaTeX）")
        }
        if let p = report.probes[.xelatex], !p.fontsNotFound.isEmpty {
            hints.append("部分系统字体 XeLaTeX 无法加载（\(p.fontsNotFound.joined(separator: "、"))）。可在“字体册”中下载这些字体，或在设置中换用其它字体；应用会自动改用可用的字体。")
        }
        return hints.joined(separator: "\n")
    }
}
