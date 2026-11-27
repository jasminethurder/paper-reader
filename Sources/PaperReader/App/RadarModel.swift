import SwiftUI
import PaperCore

/// 领域追踪中间栏的三个分页
enum RadarTab: String, CaseIterable, Identifiable {
    case picks, later, done
    var id: String { rawValue }
    var label: String {
        switch self {
        case .picks: return "推荐"
        case .later: return "稍后读"
        case .done: return "已处理"
        }
    }
}

/// 领域追踪：关注的方向、每个方向的精选与综述
@Observable
@MainActor
final class RadarModel {
    @ObservationIgnored weak var app: AppModel?
    @ObservationIgnored private var store: RadarStore?

    var topics: [ResearchTopic] = []
    var states: [String: TopicState] = [:]
    /// 正在搜索的方向 → 当前进度
    var running: [String: String] = [:]
    /// 正在生成综述的方向
    var summarizing: Set<String> = []
    var liveSummary: [String: String] = [:]
    /// 正在翻译摘要的条目
    var translating: Set<String> = []
    /// 中间栏选中的条目
    var selectedItem: String?
    var tab: RadarTab = .picks
    /// 正在编辑的方向（nil 表示没有打开编辑窗口）
    var editing: ResearchTopic?
    var editingIsNew = false
    @ObservationIgnored private var tasks: [String: Task<Void, Never>] = [:]

    // MARK: 加载与保存

    func load(libraryRoot: URL) {
        for t in tasks.values { t.cancel() }
        tasks = [:]
        running = [:]
        summarizing = []
        let s = RadarStore(libraryRoot: libraryRoot)
        store = s
        topics = s.loadTopics()
        states = Dictionary(topics.map { ($0.id, s.loadState($0.id)) }, uniquingKeysWith: { a, _ in a })
        Task.detached(priority: .background) { RadarSources.pruneCache(s.cacheDir) }
    }

    func topic(_ id: String) -> ResearchTopic? { topics.first { $0.id == id } }
    func state(_ id: String) -> TopicState { states[id] ?? TopicState() }

    private func saveTopics() { store?.saveTopics(topics) }

    private func mutate(_ id: String, _ body: (inout TopicState) -> Void) {
        var st = state(id)
        body(&st)
        states[id] = st
        store?.saveState(st, for: id)
    }

    // MARK: 方向的增删改

    func newTopic() {
        editing = ResearchTopic(name: "", icon: "scope", days: 14, picks: 12)
        editingIsNew = true
    }

    func edit(_ id: String) {
        guard let t = topic(id) else { return }
        editing = t
        editingIsNew = false
    }

    func save(_ t: ResearchTopic) {
        if let i = topics.firstIndex(where: { $0.id == t.id }) {
            topics[i] = t
        } else {
            topics.append(t)
            states[t.id] = TopicState()
            app?.sidebar = .topic(t.id)
        }
        saveTopics()
    }

    func delete(_ id: String) {
        tasks[id]?.cancel()
        topics.removeAll { $0.id == id }
        states[id] = nil
        store?.deleteState(id)
        saveTopics()
        if app?.sidebar == .topic(id) { app?.sidebar = .all }
    }

    func move(from: IndexSet, to: Int) {
        topics.move(fromOffsets: from, toOffset: to)
        saveTopics()
    }

    /// 把删掉的默认方向加回来
    func restoreDefaults() {
        for t in ResearchTopic.defaults where topic(t.id) == nil {
            topics.append(t)
            states[t.id] = store?.loadState(t.id) ?? TopicState()
        }
        saveTopics()
    }

    var missingDefaults: Bool { ResearchTopic.defaults.contains { topic($0.id) == nil } }

    // MARK: 文献库里的相关论文

    /// 文献库中属于这个方向的论文：打了同名标签，或标题 / 摘要命中关键词
    func libraryPapers(_ t: ResearchTopic) -> [Paper] {
        guard let app else { return [] }
        let matcher = TopicMatcher(t)
        return app.papers.filter { p in
            if p.tags.contains(t.name) { return true }
            guard !matcher.isEmpty else { return false }
            let text = p.title + " ; " + (p.titleZh ?? "")
            if matcher.excluded(text + " ; " + p.abstract) { return false }
            let (s, _) = matcher.score(title: text, body: p.abstract)
            return s >= 2
        }
    }

    func libraryContext(_ papers: [Paper]) -> RadarLibraryContext {
        guard let app else { return RadarLibraryContext() }
        var ctx = RadarLibraryContext()
        for p in app.papers {
            if let a = p.arxivId { ctx.arxivIds.insert(a) }
            if let u = p.sourceURL.flatMap(WebURL.normalize) { ctx.urls.insert(u.absoluteString) }
        }
        for p in papers { for a in p.authors { ctx.authors.insert(a.lowercased()) } }
        return ctx
    }

    /// 给 AI 看的文献库论文：收藏、高分、读过的排前面
    func promptPapers(_ papers: [Paper]) -> [RadarLibraryPaper] {
        papers.sorted { a, b in
            func weight(_ p: Paper) -> Int { (p.starred ? 4 : 0) + p.rating + (p.status == .finished ? 2 : p.status == .reading ? 1 : 0) }
            return weight(a) != weight(b) ? weight(a) > weight(b) : a.addedAt > b.addedAt
        }.map {
            RadarLibraryPaper(title: $0.title, year: $0.year, status: $0.status.label, starred: $0.starred, rating: $0.rating,
                              tldr: $0.tldr, note: $0.note)
        }
    }

    // MARK: 搜索近期精选

    var anyRunning: Bool { !running.isEmpty }

    func refresh(_ id: String, useAI: Bool = true) {
        guard running[id] == nil, let t = topic(id), let app, let store else { return }
        let ai = useAI && app.codexState.isReady
        let papers = libraryPapers(t)
        let library = libraryContext(papers)
        let forPrompt = promptPapers(papers)
        let prior = state(id)
        let model = app.settings.summaryModel.isEmpty ? nil : app.settings.summaryModel
        let effort = app.settings.summaryEffort
        running[id] = "正在搜索…"
        tasks[id] = Task { [weak self] in
            let harvest = await RadarEngine.collect(topic: t, state: prior, library: library, cacheDir: store.cacheDir) { stage in
                Task { @MainActor in if self?.running[id] != nil { self?.running[id] = stage } }
            }
            guard let self, !Task.isCancelled else { self?.running[id] = nil; return }
            var warnings = harvest.warnings
            var picks = RadarEngine.ruleBasedPicks(harvest.candidates, count: t.picks)
            var overview: String?
            var usedAI = false
            if ai && (!harvest.candidates.isEmpty || t.webSearch) {
                let cands = RadarEngine.curationCandidates(harvest.candidates)
                self.running[id] = t.webSearch ? "Codex 正在挑选并联网补充（\(cands.count) 条候选）…" : "Codex 正在挑选（\(cands.count) 条候选）…"
                do {
                    var opts = CodexThreadOptions(model: model, baseInstructions: Prompts.radarBase, lean: true, webSearch: t.webSearch)
                    opts.reasoningSummary = "none"
                    let r = try await CodexService.shared.complete(Prompts.radarCuration(topic: t, candidates: cands, library: forPrompt),
                                                                   options: opts, effort: effort, outputSchema: Prompts.radarSchema,
                                                                   timeout: 900, idleTimeout: 240)
                    guard let c = Prompts.parseRadar(r.text) else { throw PipelineError.aborted("Codex 返回的内容无法解析") }
                    let chosen = RadarEngine.applyCuration(c, candidates: cands, library: library, exclude: Set(prior.dismissed), limit: t.picks)
                    if chosen.isEmpty {
                        warnings.append("AI 没有挑出值得推荐的内容，下面按规则排序")
                    } else {
                        picks = chosen
                        usedAI = true
                        overview = c.overview.trimmingCharacters(in: .whitespacesAndNewlines)
                    }
                    await app.refreshRateLimit()
                } catch is CancellationError {
                    self.running[id] = nil
                    return
                } catch {
                    if Task.isCancelled { self.running[id] = nil; return }
                    warnings.append("AI 精选失败，下面按规则排序：\(error.localizedDescription)")
                }
            } else if useAI && !app.codexState.isReady {
                warnings.append("Codex 未就绪，按规则排序（装好 Codex 后可以让 AI 挑选并写推荐理由）")
            }
            self.mutate(id) { st in
                st.merge(picks: picks)
                st.lastRun = Date()
                st.lastRunAI = usedAI
                st.overview = overview?.isEmpty == false ? overview : nil
                var stats = harvest.stats
                if harvest.inLibrary > 0 { stats.append("已在文献库 \(harvest.inLibrary)") }
                st.stats = stats.joined(separator: " · ")
                st.warnings = warnings
                st.seenLinks = harvest.seenLinks
            }
            self.running[id] = nil
            self.tasks[id] = nil
            if app.sidebar != .topic(id) {
                app.toast("「\(t.name)」有 \(picks.count) 条新精选", actionLabel: "查看") { app.sidebar = .topic(id) }
            }
        }
    }

    func refreshAll() {
        for t in topics { refresh(t.id) }
    }

    func cancel(_ id: String) {
        tasks[id]?.cancel()
        tasks[id] = nil
        running[id] = nil
    }

    // MARK: 领域综述

    func summarize(_ id: String) {
        guard let t = topic(id), let app, !summarizing.contains(id) else { return }
        guard app.codexState.isReady else {
            app.toast("Codex 未就绪：请先安装并登录 Codex CLI（设置 → Codex）", error: true)
            return
        }
        let papers = promptPapers(libraryPapers(t))
        let recent = state(id).items.filter { $0.status != .dismissed }
        let model = app.settings.summaryModel.isEmpty ? nil : app.settings.summaryModel
        let effort = app.settings.summaryEffort
        summarizing.insert(id)
        liveSummary[id] = ""
        tasks["summary/" + id] = Task { [weak self] in
            var opts = CodexThreadOptions(model: model, baseInstructions: Prompts.radarSummaryBase, lean: true, webSearch: t.webSearch)
            opts.reasoningSummary = "none"
            let throttle = Throttle(interval: 0.1)
            do {
                let r = try await CodexService.shared.complete(Prompts.radarSummaryRequest(topic: t, library: papers, recent: Array(recent.prefix(25))),
                                                               options: opts, effort: effort, timeout: 1500, idleTimeout: 300) { ev in
                    if case .text(let s) = ev, throttle.ready() { Task { @MainActor in if self?.summarizing.contains(id) == true { self?.liveSummary[id] = s } } }
                }
                let md = r.text.trimmingCharacters(in: .whitespacesAndNewlines)
                if !md.isEmpty {
                    self?.mutate(id) { st in
                        st.summary = md
                        st.summaryAt = Date()
                    }
                }
                await app.refreshRateLimit()
            } catch {
                if !(error is CancellationError) { app.toast("生成综述失败：\(error.localizedDescription)", error: true, detail: "\(error)") }
            }
            self?.summarizing.remove(id)
            self?.liveSummary[id] = nil
            self?.tasks["summary/" + id] = nil
        }
    }

    func cancelSummary(_ id: String) {
        tasks["summary/" + id]?.cancel()
        tasks["summary/" + id] = nil
        summarizing.remove(id)
        liveSummary[id] = nil
    }

    // MARK: 条目操作

    func item(_ itemId: String, in topicId: String) -> RadarItem? {
        states[topicId]?.items.first { $0.id == itemId }
    }

    private func updateItem(_ itemId: String, in topicId: String, _ body: (inout RadarItem) -> Void) {
        mutate(topicId) { st in
            if let i = st.items.firstIndex(where: { $0.id == itemId }) { body(&st.items[i]) }
        }
    }

    func markSeen(_ itemId: String, in topicId: String) {
        guard let it = item(itemId, in: topicId), !it.seen else { return }
        updateItem(itemId, in: topicId) { $0.seen = true }
    }

    func setStatus(_ status: RadarItem.Status, _ itemId: String, in topicId: String) {
        updateItem(itemId, in: topicId) { $0.status = status; $0.seen = true }
        if status == .dismissed {
            mutate(topicId) { st in if !st.dismissed.contains(itemId) { st.dismissed.append(itemId) } }
            if selectedItem == itemId { selectedItem = nil }
        } else {
            mutate(topicId) { st in st.dismissed.removeAll { $0 == itemId } }
        }
    }

    /// 加入文献库（不离开领域追踪页面），并打上方向名的标签
    func addToLibrary(_ itemId: String, in topicId: String, translate: Bool = false) {
        guard let app, let it = item(itemId, in: topicId), let t = topic(topicId) else { return }
        let pid: String?
        if let a = it.arxivId {
            pid = app.addArxiv(a, reveal: false)
        } else {
            pid = app.addWebPage(it.url, reveal: false)
        }
        guard let pid else { return }
        if translate {
            if app.paper(pid)?.translation.status == .done {
                // 已经翻译过
            } else if FileManager.default.fileExists(atPath: app.files(pid).originalPDF.path) {
                app.translate(pid)
            } else {
                app.translateAfterImport.insert(pid)
            }
        }
        app.addTag(t.name, to: [pid])
        updateItem(itemId, in: topicId) { $0.status = .added; $0.paperId = pid; $0.seen = true }
        app.toast(translate ? "已加入文献库，下载完成后开始翻译" : "已加入文献库", actionLabel: "打开") { [weak app] in
            app?.sidebar = .all
            app?.selection = [pid]
        }
    }

    func openPaper(_ pid: String) {
        guard let app else { return }
        app.sidebar = .all
        app.selection = [pid]
    }

    /// 用 Codex 把摘要翻译成中文（结果保存在条目里）
    func translateSummary(_ itemId: String, in topicId: String) {
        guard let app, let it = item(itemId, in: topicId), !translating.contains(itemId) else { return }
        guard app.codexState.isReady else {
            app.toast("Codex 未就绪：请先安装并登录 Codex CLI（设置 → Codex）", error: true)
            return
        }
        let text = it.summary
        guard !text.isEmpty else { return }
        let ctx = PaperContext(title: it.title, authors: it.authors, abstract: "", categories: [])
        let model = app.settings.chatModel.isEmpty ? nil : app.settings.chatModel
        translating.insert(itemId)
        Task { [weak self] in
            var opts = CodexThreadOptions(model: model, baseInstructions: Prompts.selectionBase, lean: true)
            opts.reasoningSummary = "none"
            do {
                let r = try await CodexService.shared.complete(Prompts.translateSelection(text, ctx: ctx), options: opts, effort: "low", timeout: 300)
                let zh = r.text.trimmingCharacters(in: .whitespacesAndNewlines)
                if !zh.isEmpty { self?.updateItem(itemId, in: topicId) { $0.summaryZh = zh } }
            } catch {
                if !(error is CancellationError) { app.toast("翻译摘要失败：\(error.localizedDescription)", error: true) }
            }
            self?.translating.remove(itemId)
        }
    }

    /// 侧边栏角标：推荐里还没看过的条数
    func unseen(_ id: String) -> Int { states[id]?.unseenCount ?? 0 }
}
