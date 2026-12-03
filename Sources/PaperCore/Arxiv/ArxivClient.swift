import Foundation

public struct ArxivMetadata: Codable, Hashable, Sendable {
    public var id: ArxivID
    public var title: String
    public var abstract: String
    public var authors: [String]
    public var published: Date?
    public var updated: Date?
    public var categories: [String]
    public var primaryCategory: String?
    public var comment: String?
    public var journalRef: String?
    public var doi: String?
}

public enum SourceKind: String, Codable, Sendable {
    case tarball      // gzip 压缩的 tar 包（最常见）
    case singleTex    // 单个 gzip 压缩的 tex 文件
    case pdfOnly      // 作者只提交了 PDF
    case webPage      // 网页导入的文章（web/page.json）
    case unavailable
}

public enum ArxivError: LocalizedError {
    case invalidInput(String)
    case notFound(String)
    case badResponse(String)
    case unavailable(String)

    public var errorDescription: String? {
        switch self {
        case .invalidInput(let s): return "无法识别的 arXiv 链接或编号：\(s)"
        case .notFound(let s): return "arXiv 上找不到论文：\(s)"
        case .badResponse(let s): return "arXiv 返回了无法解析的数据：\(s)"
        case .unavailable(let s): return s
        }
    }
}

public enum ArxivClient {
    static let apiBase = "https://export.arxiv.org/api/query"

    /// 获取论文元数据（Atom API）
    public static func fetchMetadata(_ id: ArxivID) async throws -> ArxivMetadata {
        var comps = URLComponents(string: apiBase)!
        comps.queryItems = [URLQueryItem(name: "id_list", value: id.versioned), URLQueryItem(name: "max_results", value: "1")]
        let data: Data
        do { data = try await ArxivGate.shared.data(from: comps.url!) } catch is ArxivBlocked {
            return try await ArxivFallback.metadata(id)
        }
        let entries = AtomFeedParser.parse(data)
        guard let first = entries.first else { throw ArxivError.notFound(id.versioned) }
        return first
    }

    /// 一次取多篇的最新元数据（不带版本号，拿到的是最新版；备注里常有后来补上的“Accepted at …”）。最多 50 篇
    public static func fetchMetadata(bases: [String]) async throws -> [ArxivMetadata] {
        guard !bases.isEmpty else { return [] }
        var comps = URLComponents(string: apiBase)!
        comps.queryItems = [URLQueryItem(name: "id_list", value: bases.prefix(50).joined(separator: ",")), URLQueryItem(name: "max_results", value: String(min(50, bases.count)))]
        return AtomFeedParser.parse(try await ArxivGate.shared.data(from: comps.url!))
    }

    /// 搜索 arXiv（标题/作者/摘要等）
    public static func search(_ query: String, start: Int = 0, max: Int = 25, sortByDate: Bool = false) async throws -> [ArxivMetadata] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return [] }
        let searchQuery = Self.searchQuery(q)
        var comps = URLComponents(string: apiBase)!
        comps.queryItems = [
            URLQueryItem(name: "search_query", value: searchQuery),
            URLQueryItem(name: "start", value: String(start)),
            URLQueryItem(name: "max_results", value: String(max)),
            URLQueryItem(name: "sortBy", value: sortByDate ? "submittedDate" : "relevance"),
            URLQueryItem(name: "sortOrder", value: "descending"),
        ]
        do { return AtomFeedParser.parse(try await ArxivGate.shared.data(from: comps.url!)) } catch let blocked as ArxivBlocked {
            // 备用来源没有分类和翻页，只在第一页、不限分类时使用
            guard start == 0, !searchQuery.contains("cat:"),
                  let list = try await ArxivFallback.search(searchQuery, max: max, sortByDate: sortByDate) else { throw blocked }
            return list
        }
    }

    /// 搜索框里的文字 → arXiv 查询。写了 ti:、au:、cat: 等前缀就原样使用；
    /// 普通文字（包括带冒号的论文标题）按词搜索，去掉标点和虚词
    public static func searchQuery(_ q: String) -> String {
        if q.range(of: #"(^|[\s(])(ti|au|abs|co|jr|cat|rn|id|all):\S"#, options: .regularExpression) != nil { return q }
        let stop: Set<String> = ["a", "an", "the", "of", "for", "and", "in", "on", "to", "with", "is", "are", "by", "from", "at", "as", "via"]
        var words = q.split(whereSeparator: \.isWhitespace).map { $0.trimmingCharacters(in: CharacterSet(charactersIn: ",:;.?!()[]{}\"'“”‘’—–")) }.filter { !$0.isEmpty }
        if words.count > 3 {
            let kept = words.filter { !stop.contains($0.lowercased()) }
            if kept.count >= 2 { words = kept }
        }
        return words.map { "all:\($0)" }.joined(separator: " AND ")
    }

    public static func pdfURL(_ id: ArxivID) -> URL { URL(string: "https://arxiv.org/pdf/\(id.versioned)")! }
    public static func sourceURL(_ id: ArxivID) -> URL { URL(string: "https://arxiv.org/e-print/\(id.versioned)")! }

    public static func downloadPDF(_ id: ArxivID, to dest: URL, progress: (@Sendable (Double) -> Void)? = nil) async throws {
        // 先校验确实是 PDF，再替换目标文件（无效文件不会覆盖已有的 PDF）
        _ = try await HTTPClient.shared.download(from: pdfURL(id), to: dest, progress: progress) { tmp in
            let h = try FileHandle(forReadingFrom: tmp)
            defer { try? h.close() }
            let head = try h.read(upToCount: 5) ?? Data()
            if !head.starts(with: Array("%PDF".utf8)) {
                throw ArxivError.badResponse("下载的 PDF 文件无效")
            }
        }
    }

    /// 下载并解压 LaTeX 源码到 `sourceDir`。返回源码类型。
    public static func downloadSource(_ id: ArxivID, into sourceDir: URL, workDir: URL, progress: (@Sendable (Double) -> Void)? = nil) async throws -> SourceKind {
        let raw = workDir.appendingPathComponent("eprint.download")
        let resp: HTTPURLResponse
        do {
            resp = try await HTTPClient.shared.download(from: sourceURL(id), to: raw, progress: progress)
        } catch HTTPError.status(let code, _) where code == 403 || code == 404 {
            return .unavailable
        }
        defer { try? FileManager.default.removeItem(at: raw) }
        _ = resp
        return try await extractSource(raw, into: sourceDir)
    }

    /// 根据文件头判断格式并解压。先解压到临时目录，成功后才替换原有的源码目录（失败不会丢掉旧源码）。
    public static func extractSource(_ file: URL, into sourceDir: URL) async throws -> SourceKind {
        let fm = FileManager.default
        let staging = sourceDir.deletingLastPathComponent().appendingPathComponent(".source-\(UUID().uuidString.prefix(8))", isDirectory: true)
        defer { try? fm.removeItem(at: staging) }
        let kind = try await extractSourceUnchecked(file, into: staging)
        switch kind {
        case .tarball, .singleTex:
            if fm.fileExists(atPath: sourceDir.path) {
                _ = try fm.replaceItemAt(sourceDir, withItemAt: staging)
            } else {
                try fm.moveItem(at: staging, to: sourceDir)
            }
        default:
            break
        }
        return kind
    }

    static func extractSourceUnchecked(_ file: URL, into sourceDir: URL) async throws -> SourceKind {
        let fm = FileManager.default
        let head = (try? FileHandle(forReadingFrom: file).read(upToCount: 512)) ?? Data()
        let bytes = [UInt8](head)
        if bytes.starts(with: Array("%PDF".utf8)) { return .pdfOnly }
        if fm.fileExists(atPath: sourceDir.path) { try fm.removeItem(at: sourceDir) }
        try fm.ensureDirectory(sourceDir)

        let isGzip = bytes.count >= 2 && bytes[0] == 0x1f && bytes[1] == 0x8b
        if isGzip {
            // 尝试作为 tar.gz 列出内容
            let list = try await ProcessRunner.run("/usr/bin/tar", ["-tzf", file.path], timeout: 120)
            if list.succeeded && !list.stdout.isEmpty {
                let r = try await ProcessRunner.run("/usr/bin/tar", ["-xzf", file.path, "-C", sourceDir.path], timeout: 300)
                if !r.succeeded { throw ArxivError.badResponse("解压源码失败：\(r.stderr.prefix(300))") }
                sanitize(sourceDir)
                return .tarball
            }
            // 单个 gzip 文件：复制为 .gz 后 gunzip
            let gz = sourceDir.appendingPathComponent("main.tex.gz")
            try fm.copyItem(at: file, to: gz)
            let r = try await ProcessRunner.run("/usr/bin/gunzip", ["-f", gz.path], timeout: 120)
            if !r.succeeded { throw ArxivError.badResponse("解压源码失败：\(r.stderr.prefix(300))") }
            let out = sourceDir.appendingPathComponent("main.tex")
            let h2 = [UInt8]((try? FileHandle(forReadingFrom: out).read(upToCount: 8)) ?? Data())
            if h2.starts(with: Array("%PDF".utf8)) { try? fm.removeItem(at: sourceDir); return .pdfOnly }
            return .singleTex
        }
        // 非压缩 tar
        if bytes.count > 262, String(bytes: bytes[257..<262], encoding: .ascii) == "ustar" {
            let r = try await ProcessRunner.run("/usr/bin/tar", ["-xf", file.path, "-C", sourceDir.path], timeout: 300)
            if !r.succeeded { throw ArxivError.badResponse("解压源码失败") }
            sanitize(sourceDir)
            return .tarball
        }
        // 纯文本 tex
        if let s = TextFile.read(file), s.contains("\\documentclass") || s.contains("\\begin{document}") {
            try TextFile.write(s, to: sourceDir.appendingPathComponent("main.tex"))
            return .singleTex
        }
        try? fm.removeItem(at: sourceDir)
        return .unavailable
    }

    /// 删除解压出的符号链接，防止指向目录外
    static func sanitize(_ dir: URL) {
        let fm = FileManager.default
        guard let e = fm.enumerator(at: dir, includingPropertiesForKeys: [.isSymbolicLinkKey], options: []) else { return }
        for case let url as URL in e {
            if (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true {
                try? fm.removeItem(at: url)
            }
        }
    }

    /// 获取 BibTeX
    public static func fetchBibTeX(_ id: ArxivID) async throws -> String {
        let url = URL(string: "https://arxiv.org/bibtex/\(id.base)")!
        let (data, resp) = try await HTTPClient.shared.data(from: url)
        guard resp.statusCode == 200, let s = String(data: data, encoding: .utf8), s.contains("@") else {
            throw ArxivError.badResponse("BibTeX")
        }
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 本地生成 BibTeX（网络不可用时的后备）
    public static func localBibTeX(title: String, authors: [String], year: Int?, arxivId: String?, primaryCategory: String?) -> String {
        let firstAuthorLast = authors.first?.split(separator: " ").last.map(String.init)?.lowercased() ?? "anon"
        let firstWord = title.split(separator: " ").first.map { $0.lowercased().filter { $0.isLetter } } ?? "paper"
        let key = "\(firstAuthorLast)\(year.map(String.init) ?? "")\(firstWord)"
        var lines = ["@misc{\(key),", "  title = {\(title)},", "  author = {\(AuthorNames.bibtex(authors))},"]
        if let year { lines.append("  year = {\(year)},") }
        if let arxivId {
            lines.append("  eprint = {\(arxivId)},")
            lines.append("  archivePrefix = {arXiv},")
            if let primaryCategory { lines.append("  primaryClass = {\(primaryCategory)},") }
            lines.append("  url = {https://arxiv.org/abs/\(arxivId)},")
        }
        lines.append("}")
        return lines.joined(separator: "\n")
    }
}

// MARK: - Atom 解析

final class AtomFeedParser: NSObject, XMLParserDelegate {
    private var entries: [ArxivMetadata] = []
    private var inEntry = false
    private var inAuthor = false
    private var text = ""
    private var f: [String: String] = [:]
    private var authors: [String] = []
    private var categories: [String] = []
    private var primary: String?

    /// arXiv RSS（Atom 格式）：只留新提交和交叉列出的，去掉旧论文的修订
    static func parseRSS(_ data: Data) -> [ArxivMetadata] {
        let p = AtomFeedParser()
        p.rss = true
        let parser = XMLParser(data: data)
        parser.delegate = p
        parser.shouldProcessNamespaces = false
        parser.parse()
        return p.entries
    }

    private var rss = false

    static func parse(_ data: Data) -> [ArxivMetadata] {
        let p = AtomFeedParser()
        let parser = XMLParser(data: data)
        parser.delegate = p
        parser.shouldProcessNamespaces = false
        parser.parse()
        return p.entries
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
        text = ""
        switch elementName {
        case "entry":
            inEntry = true; f = [:]; authors = []; categories = []; primary = nil
        case "author":
            inAuthor = true
        case "category":
            if inEntry, let t = attributeDict["term"] { categories.append(t) }
        case "arxiv:primary_category":
            if inEntry { primary = attributeDict["term"] }
        default: break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) { text += string }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        guard inEntry else { return }
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        switch elementName {
        case "name": if inAuthor { authors.append(Self.clean(value)) }
        case "author": inAuthor = false
        case "dc:creator":
            // RSS 把作者写成一行，机构在括号里
            authors = value.replacingOccurrences(of: #"\s*\([^()]*\)"#, with: "", options: .regularExpression)
                .components(separatedBy: ", ").map(Self.clean).filter { !$0.isEmpty }
        case "id", "title", "summary", "published", "updated", "arxiv:comment", "arxiv:journal_ref", "arxiv:doi", "arxiv:announce_type":
            if !inAuthor { f[elementName] = value }
        case "entry":
            inEntry = false
            if rss {
                guard ["new", "cross"].contains(f["arxiv:announce_type"] ?? "") else { text = ""; return }
                // “arXiv:2612.00006v1 Announce Type: new Abstract: …”
                if let s = f["summary"], let r = s.range(of: "Abstract:") { f["summary"] = String(s[r.upperBound...]) }
            }
            if let idStr = f["id"], !idStr.contains("api/errors"), let id = ArxivID.parse(idStr), let title = f["title"], title != "Error" {
                let iso = ISO8601DateFormatter()
                entries.append(ArxivMetadata(
                    id: id,
                    title: Self.clean(title),
                    abstract: Self.clean(f["summary"] ?? ""),
                    authors: AuthorNames.clean(authors),
                    published: f["published"].flatMap { iso.date(from: $0) },
                    updated: f["updated"].flatMap { iso.date(from: $0) },
                    categories: categories,
                    primaryCategory: primary ?? categories.first,
                    comment: f["arxiv:comment"].map(Self.clean),
                    journalRef: f["arxiv:journal_ref"].map(Self.clean),
                    doi: f["arxiv:doi"]
                ))
            }
        default: break
        }
        text = ""
    }

    static func clean(_ s: String) -> String {
        s.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
