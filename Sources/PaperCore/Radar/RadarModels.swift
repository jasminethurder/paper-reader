import Foundation

/// 领域追踪找到的一条内容：论文、官方博客文章或新模型
public struct RadarItem: Codable, Identifiable, Hashable, Sendable {
    public enum Kind: String, Codable, Sendable {
        case paper, post, model
        public var label: String {
            switch self {
            case .paper: return "论文"
            case .post: return "文章"
            case .model: return "模型"
            }
        }
        public var symbol: String {
            switch self {
            case .paper: return "doc.text"
            case .post: return "newspaper"
            case .model: return "cube"
            }
        }
    }

    public enum Status: String, Codable, Sendable {
        /// 推荐，还没处理
        case new
        /// 稍后读
        case later
        /// 不感兴趣（之后不再推荐）
        case dismissed
        /// 已加入文献库
        case added
    }

    /// arxiv:<编号> / hf:<模型> / url:<规范化地址>
    public var id: String
    public var kind: Kind
    public var title: String
    public var authors: [String]
    /// 摘要 / 简介（英文原文）
    public var summary: String
    public var url: String
    public var arxivId: String?
    public var date: Date?
    /// 来源，例如 “arXiv · cs.RO”“HF 每日论文”“OpenAI News”
    public var source: String
    /// HF 点赞数（论文）或模型的 likes
    public var upvotes: Int?
    /// 发布机构（HF 上标注的）
    public var org: String?
    /// 命中的关键词
    public var matched: [String]
    /// 规则打分
    public var score: Double
    /// AI 精选：1–5 分
    public var aiScore: Int?
    public var titleZh: String?
    /// 一句话说明（中文）
    public var tldr: String?
    /// 推荐理由（中文）
    public var reason: String?
    /// 摘要的中文翻译
    public var summaryZh: String?
    public var status: Status
    public var seen: Bool
    public var foundAt: Date
    /// 加入文献库后对应的论文 ID
    public var paperId: String?
    /// arXiv 备注里写明的会议或期刊
    public var venue: Venue?

    public init(id: String, kind: Kind, title: String, url: String, source: String) {
        self.id = id
        self.kind = kind
        self.title = title
        self.authors = []
        self.summary = ""
        self.url = url
        self.source = source
        self.matched = []
        self.score = 0
        self.status = .new
        self.seen = false
        self.foundAt = Date()
    }

    enum CodingKeys: String, CodingKey {
        case id, kind, title, authors, summary, url, arxivId, date, source, upvotes, org, matched, score, aiScore, titleZh, tldr, reason, summaryZh, status, seen, foundAt, paperId, venue
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        kind = (try? c.decode(Kind.self, forKey: .kind)) ?? .paper
        title = (try? c.decode(String.self, forKey: .title)) ?? ""
        authors = (try? c.decode([String].self, forKey: .authors)) ?? []
        summary = (try? c.decode(String.self, forKey: .summary)) ?? ""
        url = (try? c.decode(String.self, forKey: .url)) ?? ""
        arxivId = try? c.decode(String.self, forKey: .arxivId)
        date = try? c.decode(Date.self, forKey: .date)
        source = (try? c.decode(String.self, forKey: .source)) ?? ""
        upvotes = try? c.decode(Int.self, forKey: .upvotes)
        org = try? c.decode(String.self, forKey: .org)
        matched = (try? c.decode([String].self, forKey: .matched)) ?? []
        score = (try? c.decode(Double.self, forKey: .score)) ?? 0
        aiScore = try? c.decode(Int.self, forKey: .aiScore)
        titleZh = try? c.decode(String.self, forKey: .titleZh)
        tldr = try? c.decode(String.self, forKey: .tldr)
        reason = try? c.decode(String.self, forKey: .reason)
        summaryZh = try? c.decode(String.self, forKey: .summaryZh)
        status = (try? c.decode(Status.self, forKey: .status)) ?? .new
        seen = (try? c.decode(Bool.self, forKey: .seen)) ?? false
        foundAt = (try? c.decode(Date.self, forKey: .foundAt)) ?? Date()
        paperId = try? c.decode(String.self, forKey: .paperId)
        venue = try? c.decode(Venue.self, forKey: .venue)
    }

    /// 用于加入文献库的链接：arXiv 论文用编号，其他用网址
    public var libraryLink: String { arxivId ?? url }

    public static func id(arxiv: String) -> String { "arxiv:" + arxiv }
    public static func id(url: String) -> String {
        "url:" + (WebURL.normalize(url)?.absoluteString ?? url)
    }
}

/// 一个方向的追踪状态：推荐列表、稍后读、已忽略、综述
public struct TopicState: Codable, Sendable {
    public var items: [RadarItem] = []
    public var lastRun: Date?
    /// 上次是否由 AI 精选（false = 只按规则排序）
    public var lastRunAI: Bool = false
    /// AI 对这一批内容的简短点评
    public var overview: String?
    /// 各来源找到的数量，例如 “arXiv 132 · HF 每日论文 41”
    public var stats: String?
    /// 部分来源失败时的说明
    public var warnings: [String] = []
    /// 领域综述（Markdown）
    public var summary: String?
    public var summaryAt: Date?
    /// 不感兴趣的条目（之后不再推荐）
    public var dismissed: [String] = []
    /// 新闻列表网页上已经见过的链接（来源 ID → 链接）
    public var seenLinks: [String: [String]] = [:]

    public init() {}

    enum CodingKeys: String, CodingKey { case items, lastRun, lastRunAI, overview, stats, warnings, summary, summaryAt, dismissed, seenLinks }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        items = (try? c.decode([RadarItem].self, forKey: .items)) ?? []
        lastRun = try? c.decode(Date.self, forKey: .lastRun)
        lastRunAI = (try? c.decode(Bool.self, forKey: .lastRunAI)) ?? false
        overview = try? c.decode(String.self, forKey: .overview)
        stats = try? c.decode(String.self, forKey: .stats)
        warnings = (try? c.decode([String].self, forKey: .warnings)) ?? []
        summary = try? c.decode(String.self, forKey: .summary)
        summaryAt = try? c.decode(Date.self, forKey: .summaryAt)
        dismissed = (try? c.decode([String].self, forKey: .dismissed)) ?? []
        seenLinks = (try? c.decode([String: [String]].self, forKey: .seenLinks)) ?? [:]
    }

    /// 推荐中、还没点开过的条数（侧边栏角标）
    public var unseenCount: Int { items.filter { $0.status == .new && !$0.seen }.count }

    /// 用新一轮的精选替换推荐列表：稍后读、已加入的保留；没处理的旧推荐被替换
    public mutating func merge(picks: [RadarItem], keepLimit: Int = 300) {
        var kept = items.filter { $0.status == .later || $0.status == .added || $0.status == .dismissed }
        let keptIds = Set(kept.map(\.id))
        let old = Dictionary(items.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var fresh: [RadarItem] = []
        for var p in picks where !keptIds.contains(p.id) {
            // 上一轮已经推荐过并点开看过的，保持“已看过”
            if let o = old[p.id] { p.seen = o.seen; p.foundAt = o.foundAt }
            fresh.append(p)
        }
        // 已忽略的只留最近的一部分（ID 另外记在 dismissed 里）
        let dismissedItems = kept.filter { $0.status == .dismissed }
        if dismissedItems.count > 60 {
            let drop = Set(dismissedItems.sorted { $0.foundAt > $1.foundAt }.dropFirst(60).map(\.id))
            kept.removeAll { drop.contains($0.id) }
        }
        items = fresh + kept
        if items.count > keepLimit { items = Array(items.prefix(keepLimit)) }
        if dismissed.count > 2000 { dismissed = Array(dismissed.suffix(2000)) }
    }
}

/// 领域追踪的数据：文献库目录下的 radar/
public final class RadarStore: @unchecked Sendable {
    public let dir: URL
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder

    public init(libraryRoot: URL) {
        dir = libraryRoot.appendingPathComponent("radar", isDirectory: true)
        encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
    }

    var topicsURL: URL { dir.appendingPathComponent("topics.json") }
    func stateURL(_ id: String) -> URL { dir.appendingPathComponent("\(id).json") }
    public var cacheDir: URL { dir.appendingPathComponent("cache", isDirectory: true) }

    /// 还没有配置过时返回默认的三个方向
    public func loadTopics() -> [ResearchTopic] {
        guard let data = try? Data(contentsOf: topicsURL) else { return ResearchTopic.defaults }
        return (try? decoder.decode([ResearchTopic].self, from: data)) ?? ResearchTopic.defaults
    }

    public func saveTopics(_ topics: [ResearchTopic]) {
        write(topics, to: topicsURL)
    }

    public func loadState(_ id: String) -> TopicState {
        guard let data = try? Data(contentsOf: stateURL(id)) else { return TopicState() }
        return (try? decoder.decode(TopicState.self, from: data)) ?? TopicState()
    }

    public func saveState(_ state: TopicState, for id: String) {
        write(state, to: stateURL(id))
    }

    public func deleteState(_ id: String) {
        try? FileManager.default.removeItem(at: stateURL(id))
    }

    private func write<T: Encodable>(_ value: T, to url: URL) {
        do {
            try FileManager.default.ensureDirectory(dir)
            try encoder.encode(value).write(to: url, options: .atomic)
        } catch {
            LibraryStore.reportWriteError("保存领域追踪数据失败：\(error.localizedDescription)")
        }
    }
}
