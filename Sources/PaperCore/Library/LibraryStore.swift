import Foundation

/// 单篇论文在磁盘上的文件布局
public struct PaperFiles: Sendable {
    public let dir: URL
    public init(dir: URL) { self.dir = dir }

    public var metadata: URL { dir.appendingPathComponent("paper.json") }
    public var originalPDF: URL { dir.appendingPathComponent("original.pdf") }
    public var translatedPDF: URL { dir.appendingPathComponent("translated.pdf") }
    var supplementsDir: URL { dir.appendingPathComponent("supplements", isDirectory: true) }
    public var supplementaryPDFs: [URL] {
        let files = try? FileManager.default.contentsOfDirectory(at: supplementsDir,
                                                                 includingPropertiesForKeys: nil, options: .skipsHiddenFiles)
        return (files ?? []).filter { $0.pathExtension.lowercased() == "pdf" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }
    public var sourceDir: URL { dir.appendingPathComponent("source", isDirectory: true) }
    public var buildDir: URL { dir.appendingPathComponent("build_zh", isDirectory: true) }
    public var segments: URL { dir.appendingPathComponent("segments.json") }
    public var bilingual: URL { dir.appendingPathComponent("bilingual.json") }
    public var glossary: URL { dir.appendingPathComponent("glossary.json") }
    public var summary: URL { dir.appendingPathComponent("summary.md") }
    public var summaryBrief: URL { dir.appendingPathComponent("summary_brief.json") }
    public var notes: URL { dir.appendingPathComponent("notes.md") }
    public var chat: URL { dir.appendingPathComponent("chat.json") }
    public var fulltext: URL { dir.appendingPathComponent("fulltext.txt") }
    public var bibtex: URL { dir.appendingPathComponent("citation.bib") }
    public var logsDir: URL { dir.appendingPathComponent("logs", isDirectory: true) }
    public var compileLog: URL { logsDir.appendingPathComponent("compile.log") }
    public var translateLog: URL { logsDir.appendingPathComponent("translate.log") }
    public func annotations(for doc: String) -> URL { dir.appendingPathComponent("annotations.\(doc).json") }
}

public enum LibraryError: LocalizedError {
    case alreadyExists(String)
    public var errorDescription: String? {
        switch self {
        case .alreadyExists(let t): return "文献库中已存在：\(t)"
        }
    }
}

/// 文献库存储：每篇论文一个文件夹（paper.json + PDF + 源码 + 译文 ...），
/// 另有 library.json 保存分类和标签颜色。按文件夹存储便于用 iCloud Drive / 网盘在多台 Mac 间同步。
public final class LibraryStore: @unchecked Sendable {
    public let root: URL
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder
    private let ioQueue = DispatchQueue(label: "library.io", qos: .utility)

    public init(root: URL) {
        self.root = root
        encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
    }

    /// 创建目录（可能触发 macOS 的文件夹授权请求，应在后台线程调用）
    public func prepare() {
        try? FileManager.default.ensureDirectory(papersDir)
    }

    public var papersDir: URL { root.appendingPathComponent("papers", isDirectory: true) }
    public var indexURL: URL { root.appendingPathComponent("library.json") }

    public func files(for id: String) -> PaperFiles {
        PaperFiles(dir: papersDir.appendingPathComponent(id, isDirectory: true))
    }

    public func exists(_ id: String) -> Bool {
        FileManager.default.fileExists(atPath: files(for: id).metadata.path)
    }

    // MARK: 读取

    public func loadIndex() -> LibraryIndex {
        guard let data = try? Data(contentsOf: indexURL), let idx = try? decoder.decode(LibraryIndex.self, from: data) else {
            return LibraryIndex()
        }
        return idx
    }

    public func loadAllPapers() -> [Paper] {
        let fm = FileManager.default
        guard let dirs = try? fm.contentsOfDirectory(at: papersDir, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else { return [] }
        var result: [Paper] = []
        result.reserveCapacity(dirs.count)
        for d in dirs {
            let meta = d.appendingPathComponent("paper.json")
            guard let data = try? Data(contentsOf: meta), var p = try? decoder.decode(Paper.self, from: data) else { continue }
            // 文件夹名为准（防止手动改名导致不一致）
            p.id = d.lastPathComponent
            // 若上次运行中途退出，修正“进行中”状态
            if p.translation.status == .running { p.translation.status = .cancelled; p.translation.stage = "已中断" }
            if p.summaryStatus == .running { p.summaryStatus = .cancelled }
            result.append(p)
        }
        return result
    }

    // MARK: 写入

    public func save(_ paper: Paper) {
        let url = files(for: paper.id).metadata
        guard let data = try? encoder.encode(paper) else { return }
        ioQueue.async {
            try? FileManager.default.ensureDirectory(url.deletingLastPathComponent())
            try? data.write(to: url, options: .atomic)
        }
    }

    public func saveSync(_ paper: Paper) throws {
        let url = files(for: paper.id).metadata
        try FileManager.default.ensureDirectory(url.deletingLastPathComponent())
        try encoder.encode(paper).write(to: url, options: .atomic)
    }

    public func saveIndex(_ index: LibraryIndex) {
        guard let data = try? encoder.encode(index) else { return }
        let url = indexURL
        ioQueue.async { try? data.write(to: url, options: .atomic) }
    }

    /// 附件单独保存，阅读时接在正文之后，已有的页码保持不变。
    public func addSupplement(_ source: URL, to id: String) throws -> Int {
        try ioQueue.sync {
            let files = files(for: id)
            let fm = FileManager.default
            guard fm.fileExists(atPath: files.originalPDF.path) else { throw PaperPDFError.missingOriginal }
            let existing = files.supplementaryPDFs
            guard !([files.originalPDF] + existing).contains(where: { fm.contentsEqual(atPath: source.path, andPath: $0.path) }) else {
                throw PaperPDFError.alreadyAttached
            }

            // 在同一目录准备文件，验证后再发布，避免阅读器加载到只复制了一部分的附件。
            if !fm.fileExists(atPath: files.supplementsDir.path) {
                try fm.createDirectory(at: files.supplementsDir, withIntermediateDirectories: false)
            }
            let token = UUID().uuidString
            let incoming = files.supplementsDir.appendingPathComponent(".\(token).pdf")
            defer { try? fm.removeItem(at: incoming) }
            try fm.copyItem(at: source, to: incoming)
            let pageCount = try PaperPDF.read(incoming, name: source.lastPathComponent).pageCount
            let lastSequence = existing.last.flatMap { Int($0.lastPathComponent.prefix(8)) } ?? 0
            let filename = String(format: "%08d", lastSequence + 1) + "-\(token).pdf"
            try fm.moveItem(at: incoming, to: files.supplementsDir.appendingPathComponent(filename))
            return pageCount
        }
    }

    /// 移到废纸篓（可恢复）
    /// 移到废纸篓，返回废纸篓中的位置（用于撤销）
    @discardableResult
    public func trash(_ id: String) throws -> URL? {
        let dir = files(for: id).dir
        guard FileManager.default.fileExists(atPath: dir.path) else { return nil }
        var result: NSURL?
        try FileManager.default.trashItem(at: dir, resultingItemURL: &result)
        return result as URL?
    }

    /// 从废纸篓恢复
    public func restore(_ id: String, from trashed: URL) throws -> Paper? {
        let dir = files(for: id).dir
        try FileManager.default.ensureDirectory(papersDir)
        try FileManager.default.moveItem(at: trashed, to: dir)
        guard let data = try? Data(contentsOf: files(for: id).metadata) else { return nil }
        return try? decoder.decode(Paper.self, from: data)
    }

    // MARK: 通用 JSON 读写

    public func readJSON<T: Decodable>(_ type: T.Type, from url: URL) -> T? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? decoder.decode(T.self, from: data)
    }

    public func writeJSON<T: Encodable>(_ value: T, to url: URL) {
        guard let data = try? encoder.encode(value) else { return }
        ioQueue.async {
            try? FileManager.default.ensureDirectory(url.deletingLastPathComponent())
            try? data.write(to: url, options: .atomic)
        }
    }

    public func writeJSONSync<T: Encodable>(_ value: T, to url: URL) throws {
        try FileManager.default.ensureDirectory(url.deletingLastPathComponent())
        try encoder.encode(value).write(to: url, options: .atomic)
    }

    /// 等待所有异步写入完成
    public func flush() { ioQueue.sync {} }

    public static func paperId(forArxiv id: ArxivID) -> String { "arxiv-" + id.fileSafe }
}

public extension JSONEncoder {
    static var pretty: JSONEncoder {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        e.dateEncodingStrategy = .iso8601
        return e
    }
}

public extension JSONDecoder {
    static var iso: JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }
}
