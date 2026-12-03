import Foundation

/// 文献库里已有的内容（用来去重、找“你读过的作者”）
public struct RadarLibraryContext: Sendable {
    public var arxivIds: Set<String>
    /// 规范化后的网址
    public var urls: Set<String>
    /// 文献库中这个方向的论文作者（小写）
    public var authors: Set<String>

    public init(arxivIds: Set<String> = [], urls: Set<String> = [], authors: Set<String> = []) {
        self.arxivIds = arxivIds
        self.urls = urls
        self.authors = authors
    }
}

/// 一次搜索的结果
public struct RadarHarvest: Sendable {
    /// 按规则打分排好序的候选
    public var candidates: [RadarItem] = []
    /// 各来源找到的数量
    public var stats: [String] = []
    public var warnings: [String] = []
    /// 更新后的“新闻列表网页已见过的链接”
    public var seenLinks: [String: [String]] = [:]
    /// 已经在文献库里而跳过的条数
    public var inLibrary = 0
}

public enum RadarEngine {
    /// 参与打分的候选：条目本身 + 用于匹配的额外文字（例如 HF 的关键词）
    struct Candidate {
        var item: RadarItem
        var extra: String = ""
        /// 来自这个方向专门配置的来源（官方博客、机构新模型）：不要求命中关键词
        var dedicated = false
    }

    /// 从所有来源抓取最近的内容并打分排序
    public static func collect(topic: ResearchTopic, state: TopicState, library: RadarLibraryContext, cacheDir: URL?,
                               now: Date = Date(), progress: (@Sendable (String) -> Void)? = nil) async -> RadarHarvest {
        let since = now.addingTimeInterval(-Double(topic.days) * 86400)
        var harvest = RadarHarvest()
        harvest.seenLinks = state.seenLinks

        enum Fetched: Sendable {
            case arxiv(RadarSources.ArxivHarvest)
            case hf([RadarSources.HFDailyPaper])
            case feed(TopicSource, [RadarSources.FeedEntry])
            case models(TopicSource, [RadarSources.HFModel])
            case page(TopicSource, [RadarSources.PageLink])
            case failed(String, String)
        }

        progress?("正在搜索 arXiv、Hugging Face 和订阅源…")
        let results = await withTaskGroup(of: Fetched.self) { group -> [Fetched] in
            if topic.useArxiv, let q = topic.arxivSearchQuery {
                group.addTask {
                    do { return .arxiv(try await RadarSources.arxiv(query: q, since: since, cacheDir: cacheDir, now: now)) } catch { return .failed("arXiv", describe(error)) }
                }
            }
            if topic.useHFDaily {
                group.addTask {
                    do { return .hf(try await RadarSources.hfDaily(since: since, cacheDir: cacheDir)) } catch { return .failed("HF 每日论文", describe(error)) }
                }
            }
            for s in topic.sources where s.enabled && !s.value.trimmingCharacters(in: .whitespaces).isEmpty {
                group.addTask {
                    do {
                        switch s.kind {
                        case .feed:
                            guard let u = URL(string: s.value.trimmingCharacters(in: .whitespaces)) else { return .failed(s.displayName, "地址无效") }
                            return .feed(s, try await RadarSources.feed(u))
                        case .hfOrg:
                            return .models(s, try await RadarSources.hfModels(org: s.value, since: since))
                        case .page:
                            guard let u = URL(string: s.value.trimmingCharacters(in: .whitespaces)) else { return .failed(s.displayName, "地址无效") }
                            return .page(s, try await RadarSources.pageLinks(u))
                        }
                    } catch {
                        return .failed(s.displayName, describe(error))
                    }
                }
            }
            var out: [Fetched] = []
            for await r in group { out.append(r) }
            return out
        }

        var byId: [String: Candidate] = [:]
        var order: [String] = []
        func put(_ c: Candidate) {
            if byId[c.item.id] == nil { order.append(c.item.id) }
            byId[c.item.id] = c
        }
        var arxivFallback = false
        var arxivCount = 0, hfCount = 0, postCount = 0, modelCount = 0
        var hfPapers: [RadarSources.HFDailyPaper] = []

        for r in results {
            switch r {
            case .arxiv(let got):
                arxivCount = got.papers.count
                if let n = got.note { harvest.warnings.append("arXiv " + n); arxivFallback = true }
                for m in got.papers {
                    var it = RadarItem(id: RadarItem.id(arxiv: m.id.base), kind: .paper, title: RadarSources.stripLatex(m.title),
                                       url: "https://arxiv.org/abs/\(m.id.base)", source: "arXiv" + (m.primaryCategory.map { " · \($0)" } ?? ""))
                    it.authors = m.authors
                    it.summary = RadarSources.stripLatex(m.abstract)
                    it.arxivId = m.id.base
                    it.date = m.published
                    it.venue = VenueDetector.stated(m)
                    put(Candidate(item: it))
                }
            case .hf(let list):
                hfPapers = list
            case .feed(let s, let entries):
                // 没有日期的条目只看最前面几条
                var undated = 0
                for e in entries {
                    if let d = e.date { if d < since { continue } } else { undated += 1; if undated > 5 { continue } }
                    var it = RadarItem(id: RadarItem.id(url: e.link), kind: .post, title: e.title, url: e.link, source: s.displayName)
                    it.summary = e.summary
                    it.authors = e.authors
                    it.date = e.date
                    if let aid = ArxivID.parse(e.link), e.link.contains("arxiv.org") { it.arxivId = aid.base; it.kind = .paper }
                    put(Candidate(item: it, dedicated: true))
                    postCount += 1
                }
            case .models(let s, let models):
                for m in models {
                    let short = m.id.split(separator: "/").last.map(String.init) ?? m.id
                    var it = RadarItem(id: "hf:" + m.id, kind: .model, title: short, url: "https://huggingface.co/\(m.id)", source: "Hugging Face · \(s.displayName)")
                    var parts = ["\(s.displayName) 在 Hugging Face 上发布的新模型 \(m.id)"]
                    if let p = m.pipeline { parts.append("任务类型：\(p)") }
                    if m.downloads > 0 { parts.append("下载 \(m.downloads) 次") }
                    if !m.variants.isEmpty { parts.append("同时发布：" + m.variants.prefix(6).map { $0.split(separator: "/").last.map(String.init) ?? $0 }.joined(separator: "、")) }
                    it.summary = parts.joined(separator: "；")
                    it.upvotes = m.likes
                    it.org = s.displayName
                    it.date = m.created
                    put(Candidate(item: it, dedicated: true))
                    modelCount += 1
                }
            case .page(let s, let links):
                // 只看没见过的链接；第一次用时，没有日期的只看列表页最前面几条
                let seen = Set(state.seenLinks[s.id] ?? [])
                let first = seen.isEmpty
                for (i, l) in links.enumerated() {
                    if seen.contains(l.url) { continue }
                    if let d = l.date { if d < since { continue } } else if first && i >= 8 { continue }
                    var it = RadarItem(id: RadarItem.id(url: l.url), kind: .post, title: l.title, url: l.url, source: s.displayName)
                    it.summary = l.summary
                    it.date = l.date
                    put(Candidate(item: it, dedicated: true))
                    postCount += 1
                }
                harvest.seenLinks[s.id] = Array((links.map(\.url) + (state.seenLinks[s.id] ?? [])).uniqued().prefix(300))
            case .failed(let name, let msg):
                harvest.warnings.append("\(name)：\(msg)")
            }
        }

        // HF 每日论文：和 arXiv 的结果合并（带上点赞数）；其他方向的论文按关键词过滤
        let matcher = TopicMatcher(topic)
        for p in hfPapers {
            let base = ArxivID.parse(p.arxivId)?.base ?? p.arxivId
            let id = RadarItem.id(arxiv: base)
            if var c = byId[id] {
                c.item.upvotes = max(c.item.upvotes ?? 0, p.upvotes)
                c.item.org = c.item.org ?? p.org
                c.extra = p.keywords.joined(separator: " ; ")
                byId[id] = c
                continue
            }
            let kw = p.keywords.joined(separator: " ; ")
            guard !matcher.matches(p.title + " ; " + p.summary + " ; " + kw).isEmpty else { continue }
            if let pub = p.published, pub < since.addingTimeInterval(-7 * 86400) { continue }
            var it = RadarItem(id: id, kind: .paper, title: p.title, url: "https://arxiv.org/abs/\(base)", source: "HF 每日论文")
            it.authors = p.authors
            it.summary = p.summary
            it.arxivId = base
            it.date = p.published
            it.upvotes = p.upvotes
            it.org = p.org
            put(Candidate(item: it, extra: kw))
            hfCount += 1
        }

        if topic.useArxiv { harvest.stats.append("arXiv \(arxivCount)" + (arxivFallback ? "（备用来源）" : "")) }
        if topic.useHFDaily { harvest.stats.append("HF 每日论文 \(hfPapers.count)（相关 \(hfCount)）") }
        if postCount > 0 { harvest.stats.append("文章 \(postCount)") }
        if modelCount > 0 { harvest.stats.append("新模型 \(modelCount)") }

        let (ranked, skipped) = rank(order.compactMap { byId[$0] }, topic: topic, library: library,
                                     exclude: Set(state.dismissed + state.items.filter { $0.status != .new }.map(\.id)), now: now)
        harvest.candidates = ranked
        harvest.inLibrary = skipped
        return harvest
    }

    /// 规则打分：关键词命中 + 社区热度 + 新鲜度 + 来源 + 与文献库的关系
    static func rank(_ cands: [Candidate], topic: ResearchTopic, library: RadarLibraryContext, exclude: Set<String>, now: Date) -> ([RadarItem], Int) {
        let matcher = TopicMatcher(topic)
        var out: [RadarItem] = []
        var inLibrary = 0
        for c in cands {
            var it = c.item
            if exclude.contains(it.id) { continue }
            if let a = it.arxivId, library.arxivIds.contains(a) { inLibrary += 1; continue }
            if let u = WebURL.normalize(it.url)?.absoluteString, library.urls.contains(u) { inLibrary += 1; continue }
            let body = it.summary + " ; " + c.extra
            if matcher.excluded(it.title + " ; " + body) { continue }
            let (kw, matched) = matcher.score(title: it.title, body: body)
            it.matched = matched
            var score = kw
            var why: [String] = []
            if kw == 0 {
                // 论文必须和这个方向相关；官方来源的文章、新模型不要求命中关键词
                if !c.dedicated && it.source.hasPrefix("HF") { continue }
                score = c.dedicated ? 0 : 0.5
            }
            if it.kind == .post {
                // 发布类文章（新模型、技术报告）加分；客户案例、招聘之类减分
                if isAnnouncement(it.title) { score += 3; why.append("发布") }
                if isMarketing(it.url) { score -= 4 }
            }
            if let up = it.upvotes, up > 0 {
                score += it.kind == .model ? log2(1 + Double(up)) / 1.3 : log2(1 + Double(up)) * 1.6
                why.append(it.kind == .model ? "HF \(up) 赞" : "HF 社区 \(up) 赞")
            }
            if let d = it.date {
                let age = max(0, now.timeIntervalSince(d)) / 86400
                score += 2 * max(0, 1 - age / Double(max(1, topic.days)))
            } else {
                score += 1
            }
            if c.dedicated { score += kw > 0 ? 3 : 1.5 }
            let common = it.authors.filter { library.authors.contains($0.lowercased()) }
            if !common.isEmpty {
                score += 2.5
                why.append("文献库里有 \(common.prefix(2).joined(separator: "、")) 的论文")
            }
            if !matched.isEmpty { why.append("命中：" + matched.prefix(4).joined(separator: "、")) }
            it.score = (score * 10).rounded() / 10
            it.reason = why.isEmpty ? nil : why.joined(separator: " · ")
            out.append(it)
        }
        out.sort { a, b in a.score != b.score ? a.score > b.score : (a.date ?? .distantPast) > (b.date ?? .distantPast) }
        return (out, inLibrary)
    }

    static func isAnnouncement(_ title: String) -> Bool {
        let t = title.lowercased()
        return ["introducing", "announcing", "now available", "release", "launch", "technical report", "system card", "model card",
                "our next", "meet ", "发布", "推出", "上线", "开源"].contains { t.contains($0) }
    }

    static func isMarketing(_ url: String) -> Bool {
        let u = url.lowercased()
        return ["/customer-stories/", "/customers/", "/business/", "/careers", "/jobs", "/events/", "/webinar", "/case-studies/"].contains { u.contains($0) }
    }

    /// 文章 / 新模型的名额：有这类来源时占三分之一左右，免得被点赞多的论文全部挤掉
    static func nonPaperQuota(_ ranked: [RadarItem], count: Int) -> Int {
        let available = ranked.filter { $0.kind != .paper && $0.score >= 4 }.count
        return min(available, max(2, count / 3))
    }

    /// 不用 AI 时的精选：论文取分数最高的，文章 / 新模型单独留名额
    public static func ruleBasedPicks(_ ranked: [RadarItem], count: Int) -> [RadarItem] {
        let quota = nonPaperQuota(ranked, count: count)
        let others = ranked.filter { $0.kind != .paper }.prefix(quota)
        let papers = ranked.filter { $0.kind == .paper }.prefix(count - others.count)
        return (Array(others) + Array(papers)).sorted { $0.score > $1.score }
    }

    /// 交给 AI 挑选的候选：分数最高的论文 + 文章 / 新模型（总数不超过 limit）
    public static func curationCandidates(_ ranked: [RadarItem], limit: Int = 45) -> [RadarItem] {
        let others = ranked.filter { $0.kind != .paper }.prefix(limit / 3)
        let papers = ranked.filter { $0.kind == .paper }.prefix(limit - others.count)
        return (Array(papers) + Array(others)).sorted { $0.score > $1.score }
    }

    /// 把 AI 精选结果用到候选上：低于 3 分的、编号无效的丢掉；联网补充的内容去重后加在后面
    public static func applyCuration(_ r: RadarCuration, candidates: [RadarItem], library: RadarLibraryContext,
                                     exclude: Set<String>, limit: Int) -> [RadarItem] {
        var out: [RadarItem] = []
        var used = Set<String>()
        for p in r.picks where p.score >= 3 && candidates.indices.contains(p.index) {
            var it = candidates[p.index]
            guard used.insert(it.id).inserted else { continue }
            it.aiScore = max(1, min(5, p.score))
            let zh = p.titleZh.trimmingCharacters(in: .whitespacesAndNewlines)
            if !zh.isEmpty && zh != it.title { it.titleZh = zh }
            if !p.tldr.trimmingCharacters(in: .whitespaces).isEmpty { it.tldr = p.tldr.trimmingCharacters(in: .whitespacesAndNewlines) }
            if !p.reason.trimmingCharacters(in: .whitespaces).isEmpty { it.reason = p.reason.trimmingCharacters(in: .whitespacesAndNewlines) }
            out.append(it)
            if out.count >= limit { break }
        }
        let known = Set(candidates.compactMap { WebURL.normalize($0.url)?.absoluteString })
        for e in r.extra.prefix(8) {
            guard let u = WebURL.normalize(e.url) else { continue }
            let url = u.absoluteString
            var it = RadarItem(id: RadarItem.id(url: url), kind: .post, title: e.title, url: url,
                               source: e.source.isEmpty ? (u.host ?? "网络") : e.source)
            if let aid = ArxivID.parse(url), url.contains("arxiv.org") {
                it.arxivId = aid.base
                it.kind = .paper
                it.id = RadarItem.id(arxiv: aid.base)
                it.url = "https://arxiv.org/abs/\(aid.base)"
            }
            if exclude.contains(it.id) || used.contains(it.id) || known.contains(url) || library.urls.contains(url) { continue }
            if let a = it.arxivId, library.arxivIds.contains(a) { continue }
            used.insert(it.id)
            it.date = RadarSources.dayFormatter.date(from: String(e.date.prefix(10)))
            it.tldr = e.tldr.isEmpty ? nil : e.tldr
            it.reason = e.reason.isEmpty ? nil : e.reason
            it.summary = e.tldr
            it.aiScore = 4
            it.matched = ["联网搜索"]
            out.append(it)
        }
        return out
    }

    static func describe(_ error: Error) -> String {
        if let u = error as? URLError {
            switch u.code {
            case .timedOut: return "请求超时"
            case .notConnectedToInternet: return "没有网络连接"
            case .cannotFindHost, .dnsLookupFailed, .cannotConnectToHost: return "连接不上（可能需要代理）"
            default: return u.localizedDescription
            }
        }
        return error.localizedDescription
    }
}

extension Array where Element: Hashable {
    /// 去重并保持顺序
    func uniqued() -> [Element] {
        var seen = Set<Element>()
        return filter { seen.insert($0).inserted }
    }
}
