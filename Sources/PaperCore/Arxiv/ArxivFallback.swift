import Foundation

/// 从 arXiv 查询语句里取出的检索词（给备用来源用）
public struct ArxivQueryTerms: Equatable, Sendable {
    public struct Term: Equatable, Sendable { public var text: String; public var titleOnly: Bool }
    public var terms: [Term]
    /// true = 全部满足（AND），false = 满足一个（OR）
    public var matchAll: Bool
    public var categories: [String]

    /// 只支持 ti: / abs: / all: / cat:；含作者等字段或 ANDNOT 时返回 nil（备用来源无法等价表达）
    public static func parse(_ query: String) -> ArxivQueryTerms? {
        guard !query.contains("ANDNOT") else { return nil }
        let re = try! NSRegularExpression(pattern: #"\b([a-z_]+):("[^"]+"|[^\s()"]+)"#)
        let ns = query as NSString
        var terms: [Term] = [], cats: [String] = []
        for m in re.matches(in: query, range: NSRange(location: 0, length: ns.length)) {
            // 这些符号在 OpenAlex 的过滤条件里有特殊含义
            let value = ns.substring(with: m.range(at: 2)).replacingOccurrences(of: #"[",|!:&]+"#, with: " ", options: .regularExpression)
                .trimmingCharacters(in: .whitespaces)
            guard !value.isEmpty else { continue }
            switch ns.substring(with: m.range(at: 1)) {
            case "ti": terms.append(Term(text: value, titleOnly: true))
            case "abs", "all": terms.append(Term(text: value, titleOnly: false))
            case "cat": cats.append(value)
            default: return nil
            }
        }
        guard !terms.isEmpty else { return nil }
        let rest = query.replacingOccurrences(of: #"\bcat:\S+(\s+OR\s+cat:\S+)*"#, with: "", options: .regularExpression)
        return ArxivQueryTerms(terms: terms, matchAll: terms.count == 1 || !rest.contains(" OR "), categories: cats)
    }

    func matches(title: String, abstract: String) -> Bool {
        func hit(_ t: Term) -> Bool {
            !TopicMatcher(keywords: [t.text]).matches(t.titleOnly ? title : title + " ; " + abstract).isEmpty
        }
        return matchAll ? terms.allSatisfy(hit) : terms.contains(where: hit)
    }
}

/// arXiv 接口不可用时的备用来源：OpenAlex（开放学术数据库）补过去一段时间，arXiv 官方 RSS 补最新一天。
/// 不抓 arXiv 网页搜索：robots.txt 不允许程序访问 /search。
public enum ArxivFallback {
    /// since 之后、符合查询的论文，以及哪部分没拿全（nil = 都正常）。两个来源都失败才报错
    public static func recent(query: String, since: Date, now: Date = Date()) async throws -> (papers: [ArxivMetadata], gap: String?) {
        guard let q = ArxivQueryTerms.parse(query) else { throw ArxivError.unavailable("查询语句用了备用来源不支持的写法") }
        async let alex = openAlex(q, since: since, now: now)
        async let rss = attempt { try await latest(q) }
        let (older, fresh) = (await alex, await rss)
        if let e = older.error, older.list.isEmpty, (try? fresh.get())?.isEmpty ?? true { throw e }
        var gaps: [String] = []
        if let e = older.error { gaps.append("OpenAlex 没取全（\(RadarEngine.describe(e))）") }
        if case .failure(let e) = fresh { gaps.append("RSS 失败（\(RadarEngine.describe(e))）") }
        return (merge(((try? fresh.get()) ?? []) + older.list, since: since), gaps.isEmpty ? nil : gaps.joined(separator: "；"))
    }

    private static func attempt<T: Sendable>(_ body: @Sendable () async throws -> T) async -> Result<T, Error> {
        do { return .success(try await body()) } catch { return .failure(error) }
    }

    /// 同一篇只留一条：RSS（信息更全）在前
    static func merge(_ list: [ArxivMetadata], since: Date) -> [ArxivMetadata] {
        var seen = Set<String>()
        return list.filter { ($0.published ?? .distantPast) >= since && seen.insert($0.id.base).inserted }
            .sorted { ($0.published ?? .distantPast) > ($1.published ?? .distantPast) }
    }

    // MARK: OpenAlex

    /// arXiv 在 OpenAlex 里的来源编号
    static let arxivSource = "S4306400194"

    static func openAlexURL(_ q: ArxivQueryTerms, since: Date?, page: Int = 1, perPage: Int = 200) -> URL {
        let field = q.terms.allSatisfy(\.titleOnly) ? "title.search" : "title_and_abstract.search"
        let quoted = q.terms.map { "\"\($0.text)\"" }
        var filters = q.matchAll ? quoted.map { "\(field):\($0)" } : ["\(field):" + quoted.joined(separator: "|")]
        filters.append("locations.source.id:\(arxivSource)")
        if let since { filters.append("from_publication_date:\(RadarSources.dayFormatter.string(from: since))") }
        var c = URLComponents(string: "https://api.openalex.org/works")!
        c.queryItems = [URLQueryItem(name: "filter", value: filters.joined(separator: ",")),
                        URLQueryItem(name: "per-page", value: String(perPage)),
                        URLQueryItem(name: "select", value: "title,publication_date,locations,authorships,abstract_inverted_index")]
        if since != nil { c.queryItems?.append(URLQueryItem(name: "sort", value: "publication_date:desc")) }
        if page > 1 { c.queryItems?.append(URLQueryItem(name: "page", value: String(page))) }
        return c.url!
    }

    /// 最多 3 页 × 200 篇（不带密钥时不能用 cursor 翻页，用普通翻页）。中途失败时保留已经拿到的
    static func openAlex(_ q: ArxivQueryTerms, since: Date, now: Date,
                         get: @Sendable (URL) async throws -> Data = { try await RadarSources.get($0) }) async -> (list: [ArxivMetadata], error: Error?) {
        var out: [ArxivMetadata] = []
        for page in 1...3 {
            do {
                guard let r = parseOpenAlex(try await get(openAlexURL(q, since: since, page: page)), now: now) else {
                    throw ArxivError.unavailable("返回了无法解析的数据")
                }
                // OpenAlex 会做词形变化，这里再按原词核对一遍
                out += r.papers.filter { q.matches(title: $0.title, abstract: $0.abstract) }
                if page * 200 >= r.total { break }
            } catch {
                return (out, error)
            }
        }
        return (out, nil)
    }

    /// 搜索框用：按相关度
    static func search(_ query: String, max: Int, sortByDate: Bool) async throws -> [ArxivMetadata]? {
        guard let q = ArxivQueryTerms.parse(query) else { return nil }
        guard let list = parseOpenAlex(try await RadarSources.get(openAlexURL(q, since: nil, perPage: min(200, max))), now: Date())?.papers else {
            throw ArxivError.unavailable("备用来源返回了无法解析的数据")
        }
        return sortByDate ? list.sorted { ($0.published ?? .distantPast) > ($1.published ?? .distantPast) } : list
    }

    private struct Response: Decodable {
        struct Meta: Decodable { var count: Int? }
        struct Location: Decodable { var landing_page_url: String? }
        struct Authorship: Decodable { struct Author: Decodable { var display_name: String? }; var author: Author? }
        struct Work: Decodable {
            var title: String?
            var publication_date: String?
            var locations: [Location]?
            var authorships: [Authorship]?
            var abstract_inverted_index: [String: [Int]]?
        }
        var meta: Meta?
        var results: [Work]
    }

    /// total：符合条件的总数
    static func parseOpenAlex(_ data: Data, now: Date) -> (papers: [ArxivMetadata], total: Int)? {
        guard let r = try? JSONDecoder().decode(Response.self, from: data) else { return nil }
        let list = r.results.compactMap { w -> ArxivMetadata? in
            guard let title = w.title, !title.isEmpty,
                  let link = (w.locations ?? []).compactMap(\.landing_page_url).first(where: { $0.contains("arxiv.org") }),
                  let id = ArxivID.parse(link) else { return nil }
            let date = w.publication_date.flatMap { RadarSources.dayFormatter.date(from: $0) }
            return ArxivMetadata(id: ArxivID(base: id.base), title: AtomFeedParser.clean(title), abstract: abstract(w.abstract_inverted_index),
                                 authors: (w.authorships ?? []).compactMap { $0.author?.display_name },
                                 published: submitted(id.base, reported: date, now: now), updated: date,
                                 categories: [], primaryCategory: nil, comment: nil, journalRef: nil, doi: nil)
        }
        return (list, r.meta?.count ?? list.count)
    }

    /// OpenAlex 用“词 → 位置”存摘要，按位置还原
    static func abstract(_ index: [String: [Int]]?) -> String {
        guard let index else { return "" }
        return index.flatMap { w, ps in ps.map { ($0, w) } }.sorted { $0.0 < $1.0 }.map(\.1).joined(separator: " ")
    }

    /// 首次提交日期。OpenAlex 给的可能是修订日期，甚至是将来的日期；arXiv 编号的前四位是首次提交的年月，以它为准
    static func submitted(_ base: String, reported: Date?, now: Date) -> Date? {
        guard base.contains("."), base.count >= 9, let yy = Int(base.prefix(2)), let mm = Int(base.dropFirst(2).prefix(2)), (1...12).contains(mm) else { return reported }
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        guard let start = cal.date(from: DateComponents(year: 2000 + yy, month: mm)),
              let next = cal.date(byAdding: .month, value: 1, to: start) else { return reported }
        let lastDay = min(next.addingTimeInterval(-86400), now)
        guard let reported else { return lastDay }
        return min(max(reported, start), lastDay)
    }

    // MARK: arXiv RSS

    /// 最新一天新提交（含交叉列出）的论文，按查询筛选
    static func latest(_ q: ArxivQueryTerms) async throws -> [ArxivMetadata] {
        // 通配（cs.*）和过多的分类体积太大，跳过
        let cats = q.categories.filter { !$0.contains("*") }.prefix(4)
        guard !cats.isEmpty else { return [] }
        let data = try await RadarSources.get(URL(string: "https://rss.arxiv.org/atom/" + cats.joined(separator: "+"))!)
        return AtomFeedParser.parseRSS(data).filter { q.matches(title: $0.title, abstract: $0.abstract) }
    }

    // MARK: 单篇论文

    /// 接口不可用时，从论文的摘要页取元数据（robots.txt 允许 /abs；只在用户添加这篇论文时取一次）
    static func metadata(_ id: ArxivID) async throws -> ArxivMetadata {
        let (data, resp) = try await HTTPClient.shared.data(from: id.absURL)
        if resp.statusCode == 404 { throw ArxivError.notFound(id.versioned) }
        guard resp.statusCode == 200 else { throw HTTPError.status(resp.statusCode, id.absURL) }
        guard let m = parseAbsPage(String(decoding: data, as: UTF8.self), id: id) else { throw ArxivError.badResponse("摘要页") }
        return m
    }

    static func parseAbsPage(_ html: String, id: ArxivID) -> ArxivMetadata? {
        func all(_ pattern: String) -> [String] {
            let re = try! NSRegularExpression(pattern: pattern, options: [.dotMatchesLineSeparators])
            let ns = html as NSString
            return re.matches(in: html, range: NSRange(location: 0, length: ns.length))
                .map { AtomFeedParser.clean(RadarSources.decodeEntities(ns.substring(with: $0.range(at: 1)))) }
        }
        func meta(_ name: String) -> [String] { all(#"<meta\s+name="\#(name)"\s+content="([^"]*)""#) }
        guard let title = meta("citation_title").first, !title.isEmpty else { return nil }
        // “姓, 名” → “名 姓”
        let authors = meta("citation_author").map { a -> String in
            let p = a.split(separator: ",", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            return p.count == 2 ? "\(p[1]) \(p[0])" : a
        }
        let abstract = meta("citation_abstract").first ?? all(#"<meta\s+property="og:description"\s+content="([^"]*)""#).first ?? ""
        func day(_ s: String?) -> Date? { s.flatMap { RadarSources.dayFormatter.date(from: $0.replacingOccurrences(of: "/", with: "-")) } }
        let subjects = all(#"<td class="tablecell subjects">(.*?)</td>"#).first ?? ""
        let re = try! NSRegularExpression(pattern: #"\(([a-z\-]+(?:\.[A-Za-z\-]+)?)\)"#)
        let ns = subjects as NSString
        let cats = re.matches(in: subjects, range: NSRange(location: 0, length: ns.length)).map { ns.substring(with: $0.range(at: 1)) }
        // 页面不写版本号；链接里指定了就沿用
        return ArxivMetadata(id: id, title: title, abstract: abstract, authors: authors, published: day(meta("citation_date").first),
                             updated: day(meta("citation_online_date").first), categories: cats, primaryCategory: cats.first,
                             comment: nil, journalRef: nil, doi: nil)
    }
}
