import Foundation

public enum ReadingStatus: String, Codable, CaseIterable, Sendable, Identifiable {
    case unread, reading, finished
    public var id: String { rawValue }
    public var label: String {
        switch self {
        case .unread: return "待读"
        case .reading: return "在读"
        case .finished: return "已读"
        }
    }
    public var symbol: String {
        switch self {
        case .unread: return "circle"
        case .reading: return "circle.lefthalf.filled"
        case .finished: return "checkmark.circle.fill"
        }
    }
}

public enum JobStatus: String, Codable, Sendable {
    case none, running, done, failed, cancelled
}

public enum TranslationMode: String, Codable, Sendable {
    case latex   // 翻译 LaTeX 源码并编译为中文 PDF
    case text    // 无源码时：基于 PDF 文本的双语文本
}

public struct TranslationInfo: Codable, Hashable, Sendable {
    public var status: JobStatus = .none
    public var progress: Double = 0
    public var stage: String?
    public var error: String?
    public var mode: TranslationMode?
    public var engine: String?
    public var model: String?
    public var totalUnits: Int = 0
    public var failedUnits: Int = 0
    public var revertedUnits: Int = 0
    public var updatedAt: Date?
    public var hasPDF: Bool = false
    public var hasBilingual: Bool = false

    public init() {}

    enum CodingKeys: String, CodingKey { case status, progress, stage, error, mode, engine, model, totalUnits, failedUnits, revertedUnits, updatedAt, hasPDF, hasBilingual }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        status = (try? c.decode(JobStatus.self, forKey: .status)) ?? .none
        progress = (try? c.decode(Double.self, forKey: .progress)) ?? 0
        stage = try? c.decode(String.self, forKey: .stage)
        error = try? c.decode(String.self, forKey: .error)
        mode = try? c.decode(TranslationMode.self, forKey: .mode)
        engine = try? c.decode(String.self, forKey: .engine)
        model = try? c.decode(String.self, forKey: .model)
        totalUnits = (try? c.decode(Int.self, forKey: .totalUnits)) ?? 0
        failedUnits = (try? c.decode(Int.self, forKey: .failedUnits)) ?? 0
        revertedUnits = (try? c.decode(Int.self, forKey: .revertedUnits)) ?? 0
        updatedAt = try? c.decode(Date.self, forKey: .updatedAt)
        hasPDF = (try? c.decode(Bool.self, forKey: .hasPDF)) ?? false
        hasBilingual = (try? c.decode(Bool.self, forKey: .hasBilingual)) ?? false
    }
}

public enum PaperOrigin: String, Codable, Sendable {
    case arxiv, local
}

public struct Paper: Codable, Identifiable, Hashable, Sendable {
    public var id: String
    public var origin: PaperOrigin
    public var arxivId: String?
    public var arxivVersion: Int?
    public var title: String
    public var titleZh: String?
    public var authors: [String]
    public var abstract: String
    public var abstractZh: String?
    public var categories: [String]
    public var primaryCategory: String?
    public var published: Date?
    public var updated: Date?
    public var comment: String?
    public var journalRef: String?
    public var doi: String?
    public var addedAt: Date
    public var lastOpenedAt: Date?
    public var collections: [String]
    public var tags: [String]
    public var starred: Bool
    public var status: ReadingStatus
    public var rating: Int
    public var lastPage: [String: Int]
    public var sourceKind: SourceKind?
    public var translation: TranslationInfo
    public var summaryStatus: JobStatus
    public var summaryUpdatedAt: Date?
    public var tldr: String?
    public var note: String?   // 列表中显示的简短备注

    public init(id: String, origin: PaperOrigin, title: String) {
        self.id = id
        self.origin = origin
        self.title = title
        self.authors = []
        self.abstract = ""
        self.categories = []
        self.addedAt = Date()
        self.collections = []
        self.tags = []
        self.starred = false
        self.status = .unread
        self.rating = 0
        self.lastPage = [:]
        self.translation = TranslationInfo()
        self.summaryStatus = .none
    }

    public var arxiv: ArxivID? { arxivId.map { ArxivID(base: $0, version: arxivVersion) } }
    public var year: Int? { published.map { Calendar(identifier: .gregorian).component(.year, from: $0) } }
    public var hasSource: Bool { sourceKind == .tarball || sourceKind == .singleTex }

    public var authorsShort: String {
        switch authors.count {
        case 0: return "未知作者"
        case 1: return authors[0]
        case 2: return "\(authors[0]), \(authors[1])"
        default: return "\(authors[0]) 等 \(authors.count) 人"
        }
    }

    public var displayTitle: String { title.isEmpty ? "未命名论文" : title }

    enum CodingKeys: String, CodingKey {
        case id, origin, arxivId, arxivVersion, title, titleZh, authors, abstract, abstractZh, categories, primaryCategory
        case published, updated, comment, journalRef, doi, addedAt, lastOpenedAt, collections, tags, starred, status, rating
        case lastPage, sourceKind, translation, summaryStatus, summaryUpdatedAt, tldr, note
    }

    // 宽松解码：缺失字段使用默认值，保证不同版本之间的兼容
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        origin = (try? c.decode(PaperOrigin.self, forKey: .origin)) ?? .local
        arxivId = try? c.decode(String.self, forKey: .arxivId)
        arxivVersion = try? c.decode(Int.self, forKey: .arxivVersion)
        title = (try? c.decode(String.self, forKey: .title)) ?? ""
        titleZh = try? c.decode(String.self, forKey: .titleZh)
        authors = (try? c.decode([String].self, forKey: .authors)) ?? []
        abstract = (try? c.decode(String.self, forKey: .abstract)) ?? ""
        abstractZh = try? c.decode(String.self, forKey: .abstractZh)
        categories = (try? c.decode([String].self, forKey: .categories)) ?? []
        primaryCategory = try? c.decode(String.self, forKey: .primaryCategory)
        published = try? c.decode(Date.self, forKey: .published)
        updated = try? c.decode(Date.self, forKey: .updated)
        comment = try? c.decode(String.self, forKey: .comment)
        journalRef = try? c.decode(String.self, forKey: .journalRef)
        doi = try? c.decode(String.self, forKey: .doi)
        addedAt = (try? c.decode(Date.self, forKey: .addedAt)) ?? Date()
        lastOpenedAt = try? c.decode(Date.self, forKey: .lastOpenedAt)
        collections = (try? c.decode([String].self, forKey: .collections)) ?? []
        tags = (try? c.decode([String].self, forKey: .tags)) ?? []
        starred = (try? c.decode(Bool.self, forKey: .starred)) ?? false
        status = (try? c.decode(ReadingStatus.self, forKey: .status)) ?? .unread
        rating = (try? c.decode(Int.self, forKey: .rating)) ?? 0
        lastPage = (try? c.decode([String: Int].self, forKey: .lastPage)) ?? [:]
        sourceKind = try? c.decode(SourceKind.self, forKey: .sourceKind)
        translation = (try? c.decode(TranslationInfo.self, forKey: .translation)) ?? TranslationInfo()
        summaryStatus = (try? c.decode(JobStatus.self, forKey: .summaryStatus)) ?? .none
        summaryUpdatedAt = try? c.decode(Date.self, forKey: .summaryUpdatedAt)
        tldr = try? c.decode(String.self, forKey: .tldr)
        note = try? c.decode(String.self, forKey: .note)
    }

    /// 用于搜索的小写文本
    public var searchBlob: String {
        var parts: [String] = [title, abstract]
        parts.append(titleZh ?? "")
        parts.append(arxivId ?? "")
        parts.append(tldr ?? "")
        parts.append(note ?? "")
        parts.append(contentsOf: authors)
        parts.append(contentsOf: tags)
        parts.append(contentsOf: categories)
        return parts.joined(separator: " ").lowercased()
    }
}

public struct PaperCollection: Codable, Identifiable, Hashable, Sendable {
    public var id: String
    public var name: String
    public var icon: String
    public var colorHex: String
    public var order: Int

    public init(id: String = UUID().uuidString, name: String, icon: String = "folder", colorHex: String = "#5B7CFA", order: Int = 0) {
        self.id = id
        self.name = name
        self.icon = icon
        self.colorHex = colorHex
        self.order = order
    }
}

public struct LibraryIndex: Codable, Sendable {
    public var version: Int = 1
    public var collections: [PaperCollection] = []
    public var tagColors: [String: String] = [:]

    public init() {}

    enum CodingKeys: String, CodingKey { case version, collections, tagColors }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = (try? c.decode(Int.self, forKey: .version)) ?? 1
        collections = (try? c.decode([PaperCollection].self, forKey: .collections)) ?? []
        tagColors = (try? c.decode([String: String].self, forKey: .tagColors)) ?? [:]
    }
}

// MARK: - 标注

public struct HighlightColor: Codable, Hashable, Sendable {
    public var hex: String
    public static let yellow = HighlightColor(hex: "#FFD84D")
    public static let green = HighlightColor(hex: "#7DDB8C")
    public static let blue = HighlightColor(hex: "#7FB8FF")
    public static let pink = HighlightColor(hex: "#FF8FB8")
    public static let purple = HighlightColor(hex: "#B99BFF")
    public static let all: [HighlightColor] = [.yellow, .green, .blue, .pink, .purple]
}

public enum AnnotationKind: String, Codable, Sendable {
    case highlight, underline, strike, note
}

public struct AnnotationRect: Codable, Hashable, Sendable {
    public var x: Double, y: Double, w: Double, h: Double
    public init(x: Double, y: Double, w: Double, h: Double) { self.x = x; self.y = y; self.w = w; self.h = h }
}

public struct PaperAnnotation: Codable, Identifiable, Hashable, Sendable {
    public var id: String
    public var kind: AnnotationKind
    public var page: Int
    public var rects: [AnnotationRect]
    public var colorHex: String
    public var text: String     // 选中的原文
    public var note: String
    public var createdAt: Date
    /// 双语视图中的高亮：所在块、语言、字符偏移
    public var anchor: String?
    public var lang: String?
    public var start: Int?
    public var end: Int?

    public init(id: String = UUID().uuidString, kind: AnnotationKind, page: Int, rects: [AnnotationRect], colorHex: String, text: String, note: String = "",
                anchor: String? = nil, lang: String? = nil, start: Int? = nil, end: Int? = nil) {
        self.id = id
        self.kind = kind
        self.page = page
        self.rects = rects
        self.colorHex = colorHex
        self.text = text
        self.note = note
        self.createdAt = Date()
        self.anchor = anchor
        self.lang = lang
        self.start = start
        self.end = end
    }

    enum CodingKeys: String, CodingKey { case id, kind, page, rects, colorHex, text, note, createdAt, anchor, lang, start, end }

    // 宽松解码：字段缺失或类型变化时使用默认值，避免一条坏数据让整个标注文件失效
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decode(String.self, forKey: .id)) ?? UUID().uuidString
        kind = (try? c.decode(AnnotationKind.self, forKey: .kind)) ?? .highlight
        page = (try? c.decode(Int.self, forKey: .page)) ?? 0
        rects = (try? c.decode([AnnotationRect].self, forKey: .rects)) ?? []
        colorHex = (try? c.decode(String.self, forKey: .colorHex)) ?? HighlightColor.yellow.hex
        text = (try? c.decode(String.self, forKey: .text)) ?? ""
        note = (try? c.decode(String.self, forKey: .note)) ?? ""
        createdAt = (try? c.decode(Date.self, forKey: .createdAt)) ?? Date()
        anchor = try? c.decode(String.self, forKey: .anchor)
        lang = try? c.decode(String.self, forKey: .lang)
        start = try? c.decode(Int.self, forKey: .start)
        end = try? c.decode(Int.self, forKey: .end)
    }

    /// 解码标注文件：逐条容错。返回 nil 表示文件整体无法解析（应保留原文件，不要覆盖）
    public static func decodeList(_ data: Data) -> [PaperAnnotation]? {
        struct Failable: Decodable {
            let value: PaperAnnotation?
            init(from decoder: Decoder) throws { value = try? PaperAnnotation(from: decoder) }
        }
        guard let list = try? JSONDecoder.iso.decode([Failable].self, from: data) else { return nil }
        return list.compactMap(\.value)
    }
}

/// 精炼总结（结构化输出）
public struct BriefSummary: Codable, Hashable, Sendable {
    public struct Point: Codable, Hashable, Sendable {
        public var title: String
        public var detail: String
    }
    public var tldr: String
    public var problem: String
    public var method: String
    public var innovations: [Point]
    public var results: [String]
    public var limitations: [String]
    public var takeaway: String
    public var keywords: [String]
    public var rating: Int
    public var difficulty: String

    /// 转成 Markdown（复制 / 存入笔记）
    public var markdown: String {
        var s = "**一句话**：\(tldr)\n\n**问题**：\(problem)\n\n**方法**：\(method)\n\n**创新点**\n"
        for (k, p) in innovations.enumerated() { s += "\(k + 1). **\(p.title)**：\(p.detail)\n" }
        s += "\n**关键结果**\n" + results.map { "- \($0)" }.joined(separator: "\n")
        s += "\n\n**局限**\n" + limitations.map { "- \($0)" }.joined(separator: "\n")
        s += "\n\n**启发**：\(takeaway)\n\n**关键词**：\(keywords.joined(separator: "、"))　**推荐精读**：\(String(repeating: "★", count: max(0, min(5, rating))))\(String(repeating: "☆", count: max(0, 5 - min(5, rating))))　**难度**：\(difficulty)"
        return s
    }
}

// MARK: - 对话

public struct ChatMessage: Codable, Identifiable, Hashable, Sendable {
    public enum Role: String, Codable, Sendable { case user, assistant, system }
    public var id: String
    public var role: Role
    public var text: String
    public var model: String?
    public var effort: String?
    public var createdAt: Date
    public var quote: String?      // 用户引用的选中文本
    public var failed: Bool

    public init(id: String = UUID().uuidString, role: Role, text: String, model: String? = nil, effort: String? = nil, quote: String? = nil) {
        self.id = id
        self.role = role
        self.text = text
        self.model = model
        self.effort = effort
        self.createdAt = Date()
        self.quote = quote
        self.failed = false
    }

    enum CodingKeys: String, CodingKey { case id, role, text, model, effort, createdAt, quote, failed }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decode(String.self, forKey: .id)) ?? UUID().uuidString
        role = (try? c.decode(Role.self, forKey: .role)) ?? .user
        text = (try? c.decode(String.self, forKey: .text)) ?? ""
        model = try? c.decode(String.self, forKey: .model)
        effort = try? c.decode(String.self, forKey: .effort)
        createdAt = (try? c.decode(Date.self, forKey: .createdAt)) ?? Date()
        quote = try? c.decode(String.self, forKey: .quote)
        failed = (try? c.decode(Bool.self, forKey: .failed)) ?? false
    }
}

public struct ChatHistory: Codable, Sendable {
    public var messages: [ChatMessage] = []
    public init() {}
}

public struct GlossaryEntry: Codable, Hashable, Sendable, Identifiable {
    public var en: String
    public var zh: String
    public var id: String { en.lowercased() }
    public init(en: String, zh: String) { self.en = en; self.zh = zh }
}
