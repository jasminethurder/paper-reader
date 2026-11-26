import SwiftUI
import AppKit
import PDFKit
import PaperCore

enum SidebarItem: Hashable {
    case all, recent, starred, translated
    case status(ReadingStatus)
    case collection(String)
    case tag(String)
}

enum PaperSort: String, CaseIterable, Identifiable {
    case added, published, title, opened
    var id: String { rawValue }
    var label: String {
        switch self {
        case .added: return "添加时间"
        case .published: return "发表时间"
        case .title: return "标题"
        case .opened: return "最近阅读"
        }
    }
}

enum JobKind: String, CaseIterable {
    case download, translate, summary, brief
    var label: String {
        switch self {
        case .download: return "下载 / 导入"
        case .translate: return "翻译"
        case .summary: return "详细精读"
        case .brief: return "精炼总结"
        }
    }
    var symbol: String {
        switch self {
        case .download: return "arrow.down.circle"
        case .translate: return "character.bubble"
        case .summary: return "sparkles"
        case .brief: return "bolt"
        }
    }
}

/// 一个后台任务的状态。用引用类型并单独观察：进度变化只会刷新显示这个任务的视图，
/// 不会让整个论文列表重新计算（以前每次进度上报都会重绘所有行）。
@Observable
@MainActor
final class JobState: Identifiable {
    nonisolated var id: String { "\(paperId)/\(kind.rawValue)" }
    nonisolated let paperId: String
    nonisolated let kind: JobKind
    var stage: String
    var progress: Double     // <0 表示不确定
    var detail: String?
    let startedAt = Date()

    init(paperId: String, kind: JobKind, stage: String, progress: Double) {
        self.paperId = paperId
        self.kind = kind
        self.stage = stage
        self.progress = progress
    }
}

/// 侧边栏各项的数量（一次遍历算出全部，代替每项各遍历一次）
struct SidebarCounts {
    var all = 0, recent = 0, starred = 0, translated = 0
    var status: [ReadingStatus: Int] = [:]
    var collection: [String: Int] = [:]
    var tag: [String: Int] = [:]

    subscript(_ item: SidebarItem) -> Int {
        switch item {
        case .all: return all
        case .recent: return recent
        case .starred: return starred
        case .translated: return translated
        case .status(let s): return status[s] ?? 0
        case .collection(let c): return collection[c] ?? 0
        case .tag(let t): return tag[t] ?? 0
        }
    }
}

/// 合并高频的进度上报，最多每 0.12 秒刷新一次界面（最后一次总会送达）
final class JobUpdateCoalescer: @unchecked Sendable {
    private let lock = NSLock()
    private var pending: (String, Double, String?)?
    private var scheduled = false
    private let apply: @MainActor (String, Double, String?) -> Void

    init(apply: @escaping @MainActor (String, Double, String?) -> Void) { self.apply = apply }

    func push(_ stage: String, _ progress: Double, _ detail: String?) {
        lock.lock()
        pending = (stage, progress, detail)
        if scheduled { lock.unlock(); return }
        scheduled = true
        lock.unlock()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { [self] in
            lock.lock()
            let v = pending
            pending = nil
            scheduled = false
            lock.unlock()
            guard let v else { return }
            MainActor.assumeIsolated { apply(v.0, v.1, v.2) }
        }
    }
}

/// 并行下载 PDF 与源码时合并两路进度
final class DownloadProgressMixer: @unchecked Sendable {
    private let lock = NSLock()
    private var pdf = 0.0
    private var source = 0.0
    private let report: @Sendable (Double) -> Void
    init(report: @escaping @Sendable (Double) -> Void) { self.report = report }
    func update(pdf f: Double? = nil, source g: Double? = nil) {
        lock.lock()
        if let f, f >= 0 { pdf = f }
        if let g, g >= 0 { source = g }
        let total = 0.05 + 0.9 * (0.6 * pdf + 0.4 * source)
        lock.unlock()
        report(total)
    }
}

struct Toast: Identifiable, Equatable {
    let id = UUID()
    var message: String
    var isError: Bool = false
    var actionLabel: String? = nil
    var action: (() -> Void)? = nil
    static func == (a: Toast, b: Toast) -> Bool { a.id == b.id }
}

enum CodexState: Equatable {
    case checking
    case ready(String)
    case missing
    case error(String)

    var isReady: Bool { if case .ready = self { return true }; return false }
}

/// 进度汇报（可在任意线程调用）
struct JobReporter: Sendable {
    let report: @Sendable (_ stage: String, _ progress: Double, _ detail: String?) -> Void
}

@Observable
@MainActor
final class AppModel {
    var settings: AppSettings {
        didSet {
            guard settings != oldValue else { return }
            settings.save()
            applySettings(old: oldValue)
        }
    }
    private(set) var store: LibraryStore
    var papers: [Paper] = [] {
        didSet { rebuildPaperIndex() }
    }
    var index = LibraryIndex()

    var sidebar: SidebarItem? = .all {
        didSet { if sidebar != oldValue { refreezeOpenedOrder() } }
    }
    var selection: Set<String> = []
    var searchText = ""
    var sort: PaperSort = .added {
        didSet { if sort != oldValue { refreezeOpenedOrder() } }
    }

    /// id → papers 中的下标（paper(id) 由 O(n) 变为 O(1)）
    @ObservationIgnored private var paperIndex: [String: Int] = [:]
    /// 搜索用的小写文本缓存（论文未变时直接复用）
    @ObservationIgnored private var blobCache: [String: (Paper, String)] = [:]
    /// “最近阅读”排序时冻结的顺序：点开一篇论文不会让它立刻跳到列表顶部
    @ObservationIgnored private var frozenOpenedOrder: [String: Int]?
    /// 点开时暂不改为“在读”，离开这篇论文时再改（否则在“待读”列表里一点就消失）
    @ObservationIgnored private var pendingReadingPromotion: Set<String> = []

    /// 只有任务开始/结束时才变化；进度在各自的 JobState 里更新
    var jobs: [String: JobState] = [:]
    @ObservationIgnored private var tasks: [String: Task<Void, Never>] = [:]

    var models: [CodexModel] = []
    var codexState: CodexState = .checking
    /// 中文排版检查结果
    var cjkReport: CJKDoctor.Report?
    var cjkChecking = false
    var codexVersion: String?
    var rateLimit: CodexRateLimit?
    var toolchain = TeXToolchain()
    var toasts: [Toast] = []
    var libraryLoaded = false
    /// 待确认删除的论文
    var pendingDelete: Set<String>?
    var showAddSheet = false
    var addSheetPrefill = ""
    var clipboardSuggestion: String?
    @ObservationIgnored private var dismissedClipboard: Set<String> = []

    /// 正在生成中的总结（流式）
    var liveSummary: [String: String] = [:]
    @ObservationIgnored private var chatSessions: [String: ChatSession] = [:]
    @ObservationIgnored private var annotationStores: [String: AnnotationStore] = [:]
    @ObservationIgnored private var writeFailObserver: NSObjectProtocol?
    @ObservationIgnored private var lastWriteError: (String, Date)?

    init() {
        let s = AppSettings.load()
        settings = s
        store = LibraryStore(root: s.libraryURL)
        ShellEnvironment.shared.setExtraPath(Self.parsePaths(s.extraPath))
        // 文献库写入失败（磁盘满、权限、iCloud 冲突等）以前会被静默忽略，现在提示用户
        LibraryStore.setWriteErrorHandler { message in
            Task { @MainActor in NotificationCenter.default.post(name: .libraryWriteFailed, object: message) }
        }
        writeFailObserver = NotificationCenter.default.addObserver(forName: .libraryWriteFailed, object: nil, queue: .main) { [weak self] n in
            guard let message = n.object as? String else { return }
            MainActor.assumeIsolated { self?.reportWriteError(message) }
        }
        // 文献库在后台加载：访问受保护文件夹时 macOS 可能弹窗授权，不能阻塞界面
        Task {
            await reloadLibrary()
            await bootstrap()
        }
    }

    static func parsePaths(_ s: String) -> [String] {
        s.split(whereSeparator: { $0 == ":" || $0 == "\n" }).map { ($0.trimmingCharacters(in: .whitespaces) as NSString).expandingTildeInPath }.filter { !$0.isEmpty }
    }

    // MARK: 启动

    func bootstrap() async {
        // 自定义代理 / 直连不依赖 shell 环境，先配置好，保证 Codex 进程启动时就用上
        HTTPClient.shared.configure(mode: settings.proxyMode, custom: settings.customProxy)
        await CodexService.shared.setPathOverride(settings.codexPath)
        // 登录 shell 环境在后台捕获；TeX 检测和 Codex 版本检查先用上次缓存的 PATH，不必等它
        // （Codex 进程本身会等环境捕获完成后再启动）
        async let envLoaded: Void = ShellEnvironment.shared.load()
        toolchain = TeXToolchain.detect()
        await refreshCodex()
        await envLoaded
        ShellEnvironment.shared.setExtraPath(Self.parsePaths(settings.extraPath))
        // “自动”模式要读终端里的 HTTPS_PROXY，环境捕获完成后再配置一次
        HTTPClient.shared.configure(mode: settings.proxyMode, custom: settings.customProxy)
        toolchain = TeXToolchain.detect()
        // 后台检查中文排版环境（有 TeX 时）
        if toolchain.hasAny { await runCJKCheck(force: false) }
    }

    /// 同样的写入错误 10 秒内只提示一次
    private func reportWriteError(_ message: String) {
        if let (last, at) = lastWriteError, last == message, Date().timeIntervalSince(at) < 10 { return }
        lastWriteError = (message, Date())
        toast(message, error: true)
    }

    func runCJKCheck(force: Bool) async {
        guard !cjkChecking else { return }
        cjkChecking = true
        toolchain = TeXToolchain.detect()
        let fonts = settings.fontSet
        let tc = toolchain
        let report = await Task.detached(priority: force ? .userInitiated : .utility) {
            await CJKDoctor.runFullCheck(preferred: fonts, toolchain: tc, useCache: !force)
        }.value
        cjkReport = report
        cjkChecking = false
    }

    func refreshCodex() async {
        codexState = .checking
        guard let v = await CodexService.shared.version() else {
            codexState = .missing
            return
        }
        codexVersion = v
        do {
            models = try await CodexService.shared.listModels(refresh: true)
            codexState = .ready(v)
            rateLimit = await CodexService.shared.rateLimit()
        } catch {
            codexState = .error(error.localizedDescription)
        }
    }

    func refreshRateLimit() async {
        if codexState.isReady { rateLimit = await CodexService.shared.rateLimit() }
    }

    private func applySettings(old: AppSettings) {
        if settings.libraryPath != old.libraryPath {
            store = LibraryStore(root: settings.libraryURL)
            chatSessions = [:]
            annotationStores = [:]
            selection = []
            Task { await reloadLibrary() }
        }
        if settings.proxyMode != old.proxyMode || settings.customProxy != old.customProxy {
            HTTPClient.shared.configure(mode: settings.proxyMode, custom: settings.customProxy)
            // Codex 进程要重启才能用上新代理；有任务在进行时不打断，下次启动时生效
            if jobs.isEmpty { Task { await CodexService.shared.shutdown() } }
        }
        if settings.extraPath != old.extraPath {
            ShellEnvironment.shared.setExtraPath(Self.parsePaths(settings.extraPath))
            toolchain = TeXToolchain.detect()
        }
        if settings.codexPath != old.codexPath {
            Task {
                await CodexService.shared.setPathOverride(settings.codexPath)
                await refreshCodex()
            }
        }
    }

    // MARK: 文献库

    func reloadLibrary() async {
        libraryLoaded = false
        let store = self.store
        let result = await Task.detached(priority: .userInitiated) { () -> LibraryLoadResult in
            store.prepare()
            return store.loadLibrary()
        }.value
        guard store === self.store else { return }
        papers = result.papers
        index = result.index
        libraryLoaded = true
        refreezeOpenedOrder()
        if !result.recovered.isEmpty {
            toast("\(result.recovered.count) 篇论文的信息文件已损坏，已从备份恢复")
        }
        if !result.unreadable.isEmpty {
            toast("\(result.unreadable.count) 篇论文的信息文件无法读取（已保留原文件）：\(result.unreadable.prefix(3).joined(separator: "、"))", error: true)
        }
        if result.indexCorrupted {
            toast("分类信息文件 library.json 已损坏，已改名保留为 library.json.corrupt-*", error: true)
        }
        if result.pendingDownload > 0 {
            toast("\(result.pendingDownload) 篇论文仍在从 iCloud 下载，稍后重新打开文献库即可看到")
        }
        // 调试：启动时自动选中某篇论文（PR_DEBUG_SELECT=<论文 ID>）
        if let sel = ProcessInfo.processInfo.environment["PR_DEBUG_SELECT"], papers.contains(where: { $0.id == sel }) {
            selection = [sel]
        }
        if index.collections.isEmpty && papers.isEmpty {
            index.collections = [
                PaperCollection(name: "待精读", icon: "bookmark", colorHex: "#E5609B", order: 0),
                PaperCollection(name: "我的方向", icon: "brain", colorHex: "#5B7CFA", order: 1),
            ]
            store.saveIndex(index)
        }
    }

    func paper(_ id: String?) -> Paper? {
        guard let id else { return nil }
        // 访问 papers 以便 SwiftUI 观察到变化
        if let i = paperIndex[id], i < papers.count, papers[i].id == id { return papers[i] }
        return papers.first { $0.id == id }
    }

    private func rebuildPaperIndex() {
        var idx: [String: Int] = [:]
        idx.reserveCapacity(papers.count)
        for (i, p) in papers.enumerated() { idx[p.id] = i }
        paperIndex = idx
        if blobCache.count > papers.count * 2 { blobCache = [:] }
    }

    private func searchBlob(_ p: Paper) -> String {
        if let (cached, blob) = blobCache[p.id], cached == p { return blob }
        let blob = p.searchBlob
        blobCache[p.id] = (p, blob)
        return blob
    }

    /// 当前排序是否为“最近阅读”
    private var sortsByOpened: Bool { (sidebar ?? .all) == .recent || sort == .opened }

    private func refreezeOpenedOrder() {
        guard sortsByOpened else { frozenOpenedOrder = nil; return }
        let ordered = papers.sorted { ($0.lastOpenedAt ?? .distantPast) > ($1.lastOpenedAt ?? .distantPast) }
        var map: [String: Int] = [:]
        for (i, p) in ordered.enumerated() { map[p.id] = i }
        frozenOpenedOrder = map
    }

    var selectedPaper: Paper? {
        selection.count == 1 ? paper(selection.first) : nil
    }

    func files(_ id: String) -> PaperFiles { store.files(for: id) }

    func update(_ id: String, save: Bool = true, _ body: (inout Paper) -> Void) {
        let i: Int
        if let k = paperIndex[id], k < papers.count, papers[k].id == id { i = k }
        else if let k = papers.firstIndex(where: { $0.id == id }) { i = k }
        else { return }
        var p = papers[i]
        body(&p)
        if p != papers[i] {
            papers[i] = p
            if save { store.save(p) }
        }
    }

    var visiblePapers: [Paper] {
        var list = papers
        switch sidebar ?? .all {
        case .all: break
        case .recent: list = list.filter { $0.lastOpenedAt != nil }
        case .starred: list = list.filter(\.starred)
        case .translated: list = list.filter { $0.translation.status == .done }
        case .status(let s): list = list.filter { $0.status == s }
        case .collection(let c): list = list.filter { $0.collections.contains(c) }
        case .tag(let t): list = list.filter { $0.tags.contains(t) }
        }
        let q = searchText.trimmingCharacters(in: .whitespaces).lowercased()
        if !q.isEmpty {
            let terms = q.split(separator: " ").map(String.init)
            list = list.filter { p in
                let blob = searchBlob(p)
                return terms.allSatisfy { blob.contains($0) }
            }
        }
        switch sortsByOpened ? .opened : sort {
        case .added: list.sort { $0.addedAt > $1.addedAt }
        case .published: list.sort { ($0.published ?? .distantPast) > ($1.published ?? .distantPast) }
        case .title: list.sort { $0.displayTitle.localizedCompare($1.displayTitle) == .orderedAscending }
        case .opened:
            if let frozen = frozenOpenedOrder {
                // 新加入的（不在冻结顺序里）排最前，其余保持进入列表时的顺序
                list.sort { (frozen[$0.id] ?? -1, $0.id) < (frozen[$1.id] ?? -1, $1.id) }
            } else {
                list.sort { ($0.lastOpenedAt ?? .distantPast) > ($1.lastOpenedAt ?? .distantPast) }
            }
        }
        return list
    }

    var allTags: [String] {
        Array(Set(papers.flatMap(\.tags))).sorted()
    }

    /// 一次遍历算出侧边栏所有数量
    func sidebarCounts() -> SidebarCounts {
        var c = SidebarCounts()
        c.all = papers.count
        for p in papers {
            if p.lastOpenedAt != nil { c.recent += 1 }
            if p.starred { c.starred += 1 }
            if p.translation.status == .done { c.translated += 1 }
            c.status[p.status, default: 0] += 1
            for col in p.collections { c.collection[col, default: 0] += 1 }
            for t in p.tags { c.tag[t, default: 0] += 1 }
        }
        return c
    }

    func count(for item: SidebarItem) -> Int { sidebarCounts()[item] }

    /// 选中一篇论文时调用：记录打开时间（“最近阅读”列表顺序保持冻结，不会跳动）
    func markOpened(_ id: String) {
        guard let p = paper(id) else { return }
        if p.status == .unread { pendingReadingPromotion.insert(id) }
        update(id) { $0.lastOpenedAt = Date() }
    }

    /// 离开一篇论文时调用：把“待读”改为“在读”
    func commitOpened(_ id: String) {
        guard pendingReadingPromotion.remove(id) != nil else { return }
        update(id) { p in if p.status == .unread { p.status = .reading } }
    }

    /// 退出前提交所有待改的阅读状态
    func commitAllOpened() {
        for id in pendingReadingPromotion { commitOpened(id) }
    }

    // MARK: 分类与标签

    func addCollection(name: String, icon: String = "folder", color: String = Palette.collectionColors[0]) {
        let c = PaperCollection(name: name, icon: icon, colorHex: color, order: (index.collections.map(\.order).max() ?? 0) + 1)
        index.collections.append(c)
        store.saveIndex(index)
    }

    func updateCollection(_ c: PaperCollection) {
        if let i = index.collections.firstIndex(where: { $0.id == c.id }) { index.collections[i] = c; store.saveIndex(index) }
    }

    func deleteCollection(_ id: String) {
        index.collections.removeAll { $0.id == id }
        store.saveIndex(index)
        for p in papers where p.collections.contains(id) { update(p.id) { $0.collections.removeAll { $0 == id } } }
        if sidebar == .collection(id) { sidebar = .all }
    }

    func moveCollections(from: IndexSet, to: Int) {
        index.collections.move(fromOffsets: from, toOffset: to)
        for i in index.collections.indices { index.collections[i].order = i }
        store.saveIndex(index)
    }

    func toggleCollection(_ cid: String, for ids: Set<String>) {
        let allIn = ids.allSatisfy { paper($0)?.collections.contains(cid) == true }
        for id in ids {
            update(id) { p in
                if allIn { p.collections.removeAll { $0 == cid } } else if !p.collections.contains(cid) { p.collections.append(cid) }
            }
        }
    }

    func addTag(_ tag: String, to ids: Set<String>) {
        let t = tag.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        for id in ids { update(id) { p in if !p.tags.contains(t) { p.tags.append(t) } } }
    }

    func removeTag(_ tag: String, from id: String) {
        update(id) { $0.tags.removeAll { $0 == tag } }
    }

    func renameTag(_ old: String, to new: String) {
        let n = new.trimmingCharacters(in: .whitespaces)
        guard !n.isEmpty, n != old else { return }
        for p in papers where p.tags.contains(old) {
            update(p.id) { q in q.tags = q.tags.map { $0 == old ? n : $0 }.reduce(into: []) { if !$0.contains($1) { $0.append($1) } } }
        }
        if sidebar == .tag(old) { sidebar = .tag(n) }
    }

    /// 请求删除（弹出确认）
    func requestDelete(_ ids: Set<String>) {
        guard !ids.isEmpty else { return }
        pendingDelete = ids
    }

    func deletePapers(_ ids: Set<String>) {
        var trashed: [(String, URL)] = []
        for id in ids {
            cancelJobs(id)
            do {
                if let u = try store.trash(id) { trashed.append((id, u)) }
            } catch { toast("删除失败：\(error.localizedDescription)", error: true) }
            chatSessions[id] = nil
            annotationStores = annotationStores.filter { !$0.key.hasPrefix(id + "/") }
        }
        papers.removeAll { ids.contains($0.id) }
        selection.subtract(ids)
        let msg = ids.count == 1 ? "已移到废纸篓" : "已将 \(ids.count) 篇论文移到废纸篓"
        toast(msg, actionLabel: trashed.isEmpty ? nil : "撤销") { [weak self] in
            self?.restorePapers(trashed)
        }
    }

    func restorePapers(_ items: [(String, URL)]) {
        var restored: [String] = []
        for (id, url) in items {
            do {
                if let p = try store.restore(id, from: url) {
                    if !papers.contains(where: { $0.id == id }) { papers.append(p) }
                    restored.append(id)
                }
            } catch {
                toast("恢复失败：\(error.localizedDescription)", error: true)
            }
        }
        if !restored.isEmpty {
            selection = Set(restored)
            toast("已恢复")
        }
    }

    // MARK: 提示

    func toast(_ message: String, error: Bool = false, actionLabel: String? = nil, action: (() -> Void)? = nil) {
        let t = Toast(message: message, isError: error, actionLabel: actionLabel, action: action)
        withAnimation(.snappy) { toasts.append(t) }
        Task {
            let seconds: UInt64 = actionLabel != nil ? 9 : (error ? 6 : 3)
            try? await Task.sleep(nanoseconds: seconds * 1_000_000_000)
            withAnimation(.snappy) { toasts.removeAll { $0.id == t.id } }
        }
    }

    func dismissToast(_ id: UUID) {
        withAnimation(.snappy) { toasts.removeAll { $0.id == id } }
    }

    // MARK: 剪贴板检测

    func checkClipboard() {
        guard settings.watchClipboard, let s = NSPasteboard.general.string(forType: .string) else { return }
        let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
        guard ArxivID.looksLikeArxiv(trimmed), let id = ArxivID.parse(trimmed) else { return }
        guard !dismissedClipboard.contains(id.base), paper(LibraryStore.paperId(forArxiv: id)) == nil else { return }
        withAnimation(.snappy) { clipboardSuggestion = trimmed }
    }

    func dismissClipboard() {
        if let s = clipboardSuggestion, let id = ArxivID.parse(s) { dismissedClipboard.insert(id.base) }
        withAnimation(.snappy) { clipboardSuggestion = nil }
    }

    // MARK: 任务

    func job(_ id: String, _ kind: JobKind) -> JobState? { jobs["\(id)/\(kind.rawValue)"] }
    /// 读 jobs（被观察），而不是 tasks（不被观察），这样视图能在任务开始/结束时刷新
    func isRunning(_ id: String, _ kind: JobKind) -> Bool { jobs["\(id)/\(kind.rawValue)"] != nil }
    var activeJobs: [JobState] { jobs.values.sorted { $0.startedAt < $1.startedAt } }

    func runJob(_ id: String, _ kind: JobKind, _ body: @escaping @MainActor (JobReporter) async throws -> Void) {
        let key = "\(id)/\(kind.rawValue)"
        guard tasks[key] == nil else { return }
        let state = JobState(paperId: id, kind: kind, stage: "准备中…", progress: -1)
        jobs[key] = state
        // 只修改这个 JobState 对象，不写回 jobs 字典，避免触发整个列表刷新
        let coalescer = JobUpdateCoalescer { [weak state] stage, progress, detail in
            guard let state else { return }
            if state.stage != stage { state.stage = stage }
            if state.progress != progress { state.progress = progress }
            if state.detail != detail { state.detail = detail }
        }
        let reporter = JobReporter { stage, progress, detail in
            coalescer.push(stage, progress, detail)
        }
        tasks[key] = Task { [weak self] in
            do {
                try await body(reporter)
            } catch is CancellationError {
            } catch CodexError.cancelled {
            } catch {
                self?.toast("\(kind.label)失败：\(error.localizedDescription)", error: true)
            }
            self?.jobs[key] = nil
            self?.tasks[key] = nil
        }
    }

    func cancelJob(_ id: String, _ kind: JobKind) {
        let key = "\(id)/\(kind.rawValue)"
        tasks[key]?.cancel()
    }

    func cancelJobs(_ id: String) {
        for k in JobKind.allCases { cancelJob(id, k) }
    }

    // MARK: 添加论文

    func addArxiv(_ input: String, collection: String? = nil) {
        guard let aid = ArxivID.parse(input) else {
            toast("无法识别的 arXiv 链接或编号", error: true)
            return
        }
        let pid = LibraryStore.paperId(forArxiv: aid)
        if paper(pid) != nil {
            selection = [pid]
            toast("这篇论文已经在文献库中")
            return
        }
        if clipboardSuggestion.flatMap(ArxivID.parse)?.base == aid.base { clipboardSuggestion = nil }
        var p = Paper(id: pid, origin: .arxiv, title: "正在获取 arXiv:\(aid.versioned)…")
        p.arxivId = aid.base
        p.arxivVersion = aid.version
        if let collection { p.collections = [collection] }
        withAnimation(.snappy) { papers.append(p) }
        try? store.saveSync(p)
        selection = [pid]
        if sidebar != .all, sidebar != nil {
            if case .collection(let c) = sidebar, c == collection {} else { sidebar = .all }
        }
        download(pid)
    }

    func download(_ pid: String) {
        guard let p = paper(pid), let aid = p.arxiv else { return }
        let files = files(pid)
        runJob(pid, .download) { [weak self] rep in
            guard let self else { return }
            rep.report("获取论文信息并下载", 0.02, nil)
            // 元数据、PDF、LaTeX 源码三者互不依赖，同时进行（以前是一个接一个）
            let mixer = DownloadProgressMixer { f in rep.report("下载 PDF 与 LaTeX 源码", f, nil) }
            async let metaTask = ArxivClient.fetchMetadata(aid)
            async let pdfTask: Void = ArxivClient.downloadPDF(aid, to: files.originalPDF) { f in mixer.update(pdf: f) }
            async let sourceTask = ArxivClient.downloadSource(aid, into: files.sourceDir, workDir: files.dir) { f in mixer.update(source: f) }
            let meta = try await metaTask
            self.update(pid) { p in
                p.title = meta.title
                p.authors = meta.authors
                p.abstract = meta.abstract
                p.categories = meta.categories
                p.primaryCategory = meta.primaryCategory
                p.published = meta.published
                p.updated = meta.updated
                p.comment = meta.comment
                p.journalRef = meta.journalRef
                p.doi = meta.doi
                p.arxivVersion = meta.id.version
            }
            try await pdfTask
            // PDF 一到就通知阅读区，不必等源码下载完
            NotificationCenter.default.post(name: .paperFilesChanged, object: pid)
            let kind = try await sourceTask
            self.update(pid) { $0.sourceKind = kind }
            rep.report("获取引用信息", 0.97, nil)
            if let bib = try? await ArxivClient.fetchBibTeX(meta.id) {
                try? TextFile.write(bib, to: files.bibtex)
            }
            // 预先准备全文（供 AI 使用）
            _ = await Task.detached { PaperText.fullText(files: files) }.value
            if self.settings.autoTranslate { self.translate(pid) }
            if self.settings.autoSummarize && self.codexState.isReady {
                switch self.settings.autoSummaryKind {
                case "detailed": self.summarize(pid)
                case "both": self.summarizeBrief(pid); self.summarize(pid)
                default: self.summarizeBrief(pid)
                }
            }
        }
    }

    // MARK: 导入本地文件

    /// 拖入或选择的本地文件：PDF、LaTeX 文件夹、.zip / .tar.gz、单个 .tex
    func importFiles(_ urls: [URL]) {
        for url in urls {
            // 文件名中含 arXiv 编号的 PDF：直接从 arXiv 获取（可得到源码与中文 PDF）
            if url.pathExtension.lowercased() == "pdf", let aid = ArxivID.parse(url.deletingPathExtension().lastPathComponent),
               ArxivID.looksLikeArxiv(aid.versioned) {
                addArxiv(aid.versioned)
                continue
            }
            Task { await importLocal(url) }
        }
    }

    private func importLocal(_ url: URL) async {
        let work = AppPaths.supportDirectory.appendingPathComponent("import-tmp", isDirectory: true)
        try? FileManager.default.ensureDirectory(work)
        do {
            let item = try await LocalImporter.analyze(url, workDir: work)
            switch item {
            case .pdf(let pdf):
                importPDF(pdf)
            case .latex(let root, let pdf, let single):
                await importLatex(root: root, pdf: pdf, singleTex: single, displayName: url.deletingPathExtension().lastPathComponent)
            case .unsupported(_, let why):
                toast(why, error: true)
            }
        } catch {
            toast("导入失败：\(error.localizedDescription)", error: true)
        }
        try? FileManager.default.removeItem(at: work)
    }

    private func newLocalId() -> String { "local-" + UUID().uuidString.prefix(8).lowercased() }

    /// 导入 LaTeX 工程（未发表论文可完整翻译成中文 PDF）
    private func importLatex(root: URL, pdf: URL?, singleTex: URL?, displayName: String) async {
        let pid = newLocalId()
        let files = files(pid)
        let copied: Result<(LatexProject, LocalImporter.Metadata), Error> = await Task.detached {
            do {
                try FileManager.default.ensureDirectory(files.dir)
                try LocalImporter.copyProject(from: root, singleTex: singleTex, to: files.sourceDir)
                let project = try LatexProject.detect(root: files.sourceDir)
                if let pdf { try? FileManager.default.copyItem(at: pdf, to: files.originalPDF) }
                return .success((project, LocalImporter.metadata(project: project)))
            } catch {
                try? FileManager.default.removeItem(at: files.dir)
                return .failure(error)
            }
        }.value
        guard case .success(let (_, meta)) = copied else {
            if case .failure(let e) = copied { toast("导入失败：\(e.localizedDescription)", error: true) }
            return
        }
        var p = Paper(id: pid, origin: .local, title: meta.title.isEmpty ? displayName : meta.title)
        p.authors = meta.authors
        p.abstract = meta.abstract
        p.sourceKind = .tarball
        p.tags = ["本地"]
        withAnimation(.snappy) { papers.append(p) }
        try? store.saveSync(p)
        selection = [pid]
        toast("已导入 LaTeX 工程：\(p.displayTitle)")
        runJob(pid, .download) { [weak self] rep in
            guard let self else { return }
            if !FileManager.default.fileExists(atPath: files.originalPDF.path) {
                rep.report("编译原文 PDF", -1, nil)
                let project = try LatexProject.detect(root: files.sourceDir)
                let (url, msg) = await LocalImporter.compileOriginal(files: files, project: project) { s in rep.report(s, -1, nil) }
                if url == nil { self.toast(msg + "。仍然可以翻译，生成中文 PDF 与双语对照。", error: true) }
                NotificationCenter.default.post(name: .paperFilesChanged, object: pid)
            }
            // 源码中的标题/作者/摘要不完整时，让 Codex 从编译出的 PDF 再识别一次
            if meta.needsReview && self.codexState.isReady && FileManager.default.fileExists(atPath: files.originalPDF.path) {
                rep.report("AI 识别论文信息", -1, nil)
                try? await self.refineMetadata(pid)
            }
            rep.report("准备全文", -1, nil)
            _ = await Task.detached { PaperText.fullText(files: files) }.value
            self.autoProcess(pid)
        }
    }

    /// 导入本地 PDF（无源码：翻译为逐段双语；可用 AI 识别论文信息）
    func importPDF(_ url: URL) {
        let pid = newLocalId()
        let files = files(pid)
        do {
            try FileManager.default.ensureDirectory(files.dir)
            try FileManager.default.copyItem(at: url, to: files.originalPDF)
        } catch {
            toast("导入失败：\(error.localizedDescription)", error: true)
            return
        }
        let doc = PDFDocument(url: files.originalPDF)
        let attrs = doc?.documentAttributes ?? [:]
        var title = (attrs[PDFDocumentAttribute.titleAttribute] as? String)?.trimmingCharacters(in: .whitespaces) ?? ""
        if title.count < 4 || title.lowercased().hasSuffix(".pdf") || title.lowercased().hasPrefix("microsoft word") { title = url.deletingPathExtension().lastPathComponent }
        var p = Paper(id: pid, origin: .local, title: title)
        if let author = attrs[PDFDocumentAttribute.authorAttribute] as? String, !author.isEmpty {
            p.authors = author.components(separatedBy: CharacterSet(charactersIn: ",;")).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        }
        if let first = doc?.page(at: 0)?.string, let r = first.range(of: "Abstract", options: .caseInsensitive) {
            p.abstract = String(first[r.upperBound...].prefix(1500)).replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        }
        p.sourceKind = .pdfOnly
        p.tags = ["本地"]
        withAnimation(.snappy) { papers.append(p) }
        try? store.saveSync(p)
        selection = [pid]
        toast("已导入 PDF：\(title)")
        runJob(pid, .download) { [weak self] rep in
            guard let self else { return }
            if self.codexState.isReady {
                rep.report("AI 识别论文信息", -1, nil)
                try? await self.refineMetadata(pid)
            }
            _ = await Task.detached { PaperText.fullText(files: files) }.value
            self.autoProcess(pid)
        }
    }

    func addSupplement(_ url: URL, to paperId: String) {
        guard paper(paperId) != nil else { return }
        let targetStore = store
        Task {
            do {
                let pages = try await Task.detached(priority: .userInitiated) {
                    try targetStore.addSupplement(url, to: paperId)
                }.value
                guard store === targetStore, paper(paperId) != nil else { return }
                NotificationCenter.default.post(name: .paperSupplementsChanged, object: paperId)
                toast("已附加 \(pages) 页补充材料")
            } catch {
                toast("附加补充材料失败：\(error.localizedDescription)", error: true)
            }
        }
    }

    /// 用 Codex 从 PDF 前两页识别标题、作者、摘要、年份
    func refineMetadata(_ pid: String) async throws {
        let pdf = files(pid).originalPDF
        let head = await Task.detached { LocalImporter.pdfHead(pdf) }.value
        guard head.count > 120 else { return }
        var opts = CodexThreadOptions(model: settings.translateModel.isEmpty ? nil : settings.translateModel, baseInstructions: Prompts.metaBase, lean: true)
        opts.reasoningSummary = "none"
        let r = try await CodexService.shared.complete(Prompts.metaRequest(head), options: opts, effort: "low", outputSchema: Prompts.metaSchema, timeout: 300)
        var t = r.text
        if let a = t.firstIndex(of: "{"), let b = t.lastIndex(of: "}") { t = String(t[a...b]) }
        guard let data = t.data(using: .utf8), let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
        update(pid) { p in
            if let title = obj["title"] as? String, title.count > 3 { p.title = title }
            if let authors = obj["authors"] as? [String], !authors.isEmpty { p.authors = authors }
            if let abs = obj["abstract"] as? String, abs.count > 40 { p.abstract = abs }
            if let y = obj["year"] as? String, let year = Int(y), (1900...2100).contains(year) {
                p.published = Calendar(identifier: .gregorian).date(from: DateComponents(year: year, month: 1, day: 1))
            }
        }
    }

    /// 导入完成后按设置自动翻译 / 总结
    private func autoProcess(_ pid: String) {
        if settings.autoTranslate && codexState.isReady { translate(pid) }
        if settings.autoSummarize && codexState.isReady {
            switch settings.autoSummaryKind {
            case "detailed": summarize(pid)
            case "both": summarizeBrief(pid); summarize(pid)
            default: summarizeBrief(pid)
            }
        }
    }

    // MARK: 翻译

    func paperContext(_ p: Paper) -> PaperContext {
        PaperContext(title: p.title, authors: p.authors, abstract: p.abstract, categories: p.categories)
    }

    func pipelineConfig(fresh: Bool) -> PipelineConfig {
        var cfg = PipelineConfig(typeset: TypesetOptions(fonts: settings.fontSet, lineSpread: settings.lineSpread))
        cfg.model = settings.translateModel.isEmpty ? nil : settings.translateModel
        cfg.effort = settings.translateEffort
        cfg.concurrency = max(1, min(12, settings.concurrency))
        cfg.useGlossary = settings.useGlossary
        cfg.style = settings.translationStyle
        cfg.preferredEngine = settings.preferredEngine
        cfg.retranslateAll = fresh
        return cfg
    }

    func translate(_ pid: String, fresh: Bool = false) {
        guard let p = paper(pid) else { return }
        guard codexState.isReady else {
            toast("Codex 未就绪：请先安装并登录 Codex CLI（设置 → Codex）", error: true)
            return
        }
        guard FileManager.default.fileExists(atPath: files(pid).originalPDF.path) || p.hasSource else {
            toast("论文还没有下载完成", error: true)
            return
        }
        let files = files(pid)
        let ctx = paperContext(p)
        let cfg = pipelineConfig(fresh: fresh)
        let style = settings.translationStyle
        let model = cfg.model, effort = cfg.effort
        let hasSource = p.hasSource
        update(pid) { q in
            q.translation.status = .running
            q.translation.error = nil
            q.translation.stage = "准备中"
            q.translation.model = model ?? self.models.first(where: \.isDefault)?.id
        }
        runJob(pid, .translate) { [weak self] rep in
            guard let self else { return }
            let progress: @Sendable (PipelineProgress) -> Void = { pr in
                let detail = pr.total > 0 ? "\(pr.done)/\(pr.total) 段" + (pr.failed > 0 ? "，\(pr.failed) 段待重试" : "") : nil
                rep.report(pr.stage, pr.fraction, detail)
            }
            do {
                let outcome: PipelineOutcome
                if hasSource {
                    let pipeline = TranslationPipeline(files: files, ctx: ctx, config: cfg, makeTranslator: { glossary in
                        CodexUnitTranslator(baseInstructions: Prompts.translationBase(ctx, glossary: glossary, style: style), model: model, effort: effort)
                    }, progress: progress)
                    outcome = try await pipeline.run()
                } else {
                    let pipeline = TextModePipeline(files: files, ctx: ctx, config: cfg, makeTranslator: { glossary in
                        CodexUnitTranslator(baseInstructions: Prompts.plainTranslationBase(ctx, glossary: glossary), model: model, effort: effort)
                    }, progress: progress)
                    outcome = try await pipeline.run()
                }
                self.update(pid) { q in
                    q.translation.status = .done
                    q.translation.progress = 1
                    q.translation.stage = outcome.pdf != nil ? "已完成" : "已生成双语对照"
                    q.translation.mode = hasSource ? .latex : .text
                    q.translation.engine = outcome.engine?.rawValue
                    q.translation.totalUnits = outcome.total
                    q.translation.failedUnits = outcome.failed
                    q.translation.revertedUnits = outcome.reverted
                    q.translation.hasPDF = outcome.pdf != nil
                    q.translation.hasBilingual = true
                    q.translation.updatedAt = Date()
                    q.translation.error = outcome.message
                    if let t = outcome.titleZh, !t.isEmpty { q.titleZh = t }
                    if let a = outcome.abstractZh, !a.isEmpty { q.abstractZh = a }
                }
                NotificationCenter.default.post(name: .paperFilesChanged, object: pid)
                let title = self.paper(pid)?.titleZh ?? p.title
                self.toast(outcome.pdf != nil ? "翻译完成：\(title)" : (outcome.message ?? "翻译完成"))
                await self.refreshRateLimit()
            } catch {
                let cancelled = error is CancellationError || (error as? CodexError).map { if case .cancelled = $0 { return true }; return false } ?? false
                self.update(pid) { q in
                    q.translation.status = cancelled ? .cancelled : .failed
                    q.translation.error = cancelled ? "已取消（已翻译的段落会保留，下次继续）" : error.localizedDescription
                    q.translation.stage = cancelled ? "已取消" : "失败"
                }
                if !cancelled { throw error }
            }
        }
    }

    func recompile(_ pid: String) {
        guard let p = paper(pid), p.hasSource else { return }
        let files = files(pid)
        let ctx = paperContext(p)
        let cfg = pipelineConfig(fresh: false)
        runJob(pid, .translate) { [weak self] rep in
            guard let self else { return }
            let pipeline = TranslationPipeline(files: files, ctx: ctx, config: cfg, makeTranslator: { _ in FakeUnitTranslator() }) { pr in
                rep.report(pr.stage, pr.fraction, nil)
            }
            let outcome = try await pipeline.rebuildOnly()
            self.update(pid) { q in
                q.translation.hasPDF = outcome.pdf != nil
                q.translation.revertedUnits = outcome.reverted
                q.translation.engine = outcome.engine?.rawValue
                q.translation.updatedAt = Date()
                if outcome.pdf != nil { q.translation.status = .done; q.translation.error = nil }
            }
            NotificationCenter.default.post(name: .paperFilesChanged, object: pid)
            self.toast(outcome.pdf != nil ? "重新编译完成" : "编译失败，请查看编译日志", error: outcome.pdf == nil)
        }
    }

    /// 让 Codex 以 agent 方式修复编译错误（可写入 build 目录并运行 TeX）
    func aiFixCompile(_ pid: String) {
        guard let p = paper(pid), p.hasSource else { return }
        let files = files(pid)
        guard let project = try? LatexProject.detect(root: files.sourceDir) else { return }
        let rel = project.mainFile.relativePath(from: files.sourceDir)
        let mainDir = files.buildDir.appendingPathComponent(rel).deletingLastPathComponent()
        let log = TextFile.read(files.compileLog) ?? ""
        let errors = LatexCompiler.parseErrors(log, mainName: project.mainName).prefix(12).map(\.message).joined(separator: "\n")
        let engine = paper(pid)?.translation.engine ?? "xelatex"
        let model = settings.chatModel.isEmpty ? nil : settings.chatModel
        runJob(pid, .translate) { [weak self] rep in
            guard let self else { return }
            rep.report("Codex 正在修复编译错误…", -1, nil)
            var opts = CodexThreadOptions(model: model, baseInstructions: nil, developerInstructions: nil, lean: false)
            opts.cwd = mainDir
            opts.sandbox = "workspace-write"
            let r = try await CodexService.shared.complete(Prompts.fixCompileRequest(mainName: project.mainName, engine: engine, errors: errors.isEmpty ? String(log.suffix(3000)) : errors),
                                                           options: opts, effort: "medium", timeout: 1800) { ev in
                if case .status(let s) = ev { rep.report(s, -1, nil) }
            }
            let pdf = mainDir.appendingPathComponent((project.mainName as NSString).deletingPathExtension + ".pdf")
            if LatexCompiler.pageCount(pdf) > 0 {
                try? FileManager.default.copyReplacing(pdf, to: files.translatedPDF)
                self.update(pid) { q in q.translation.hasPDF = true; q.translation.status = .done; q.translation.error = nil; q.translation.updatedAt = Date() }
                NotificationCenter.default.post(name: .paperFilesChanged, object: pid)
                self.toast("Codex 已修复编译问题")
            } else {
                self.toast("Codex 未能修复：\(r.text.prefix(200))", error: true)
            }
        }
    }

    // MARK: 总结

    func summarize(_ pid: String) {
        guard let p = paper(pid) else { return }
        guard codexState.isReady else {
            toast("Codex 未就绪：请先安装并登录 Codex CLI", error: true)
            return
        }
        let files = files(pid)
        let ctx = paperContext(p)
        let model = settings.summaryModel.isEmpty ? nil : settings.summaryModel
        let effort = settings.summaryEffort
        update(pid) { $0.summaryStatus = .running }
        liveSummary[pid] = ""
        runJob(pid, .summary) { [weak self] rep in
            guard let self else { return }
            rep.report("读取全文", -1, nil)
            let text = await Task.detached { PaperText.fullText(files: files) }.value
            rep.report("Codex 正在精读论文…", -1, nil)
            var opts = CodexThreadOptions(model: model, baseInstructions: Prompts.summaryBase, lean: true)
            opts.reasoningSummary = "none"
            let throttle = Throttle(interval: 0.08)
            do {
                let r = try await CodexService.shared.complete(Prompts.summaryRequest(ctx, fullText: text), options: opts, effort: effort, timeout: 1500) { ev in
                    if case .text(let t) = ev, throttle.ready() {
                        Task { @MainActor in self.liveSummary[pid] = t }
                    }
                }
                let md = r.text.trimmingCharacters(in: .whitespacesAndNewlines)
                try TextFile.write(md, to: files.summary)
                self.liveSummary[pid] = nil
                let hasBrief = self.loadBrief(pid) != nil
                self.update(pid) { q in
                    q.summaryStatus = .done
                    q.summaryUpdatedAt = Date()
                    if !hasBrief || q.tldr == nil { q.tldr = Self.extractTLDR(md) }
                }
                NotificationCenter.default.post(name: .paperFilesChanged, object: pid)
                await self.refreshRateLimit()
            } catch {
                self.liveSummary[pid] = nil
                self.update(pid) { $0.summaryStatus = (error is CancellationError) ? .cancelled : .failed }
                throw error
            }
        }
    }

    /// 精炼总结：结构化输出，30 秒读懂
    func summarizeBrief(_ pid: String) {
        guard let p = paper(pid) else { return }
        guard codexState.isReady else {
            toast("Codex 未就绪：请先安装并登录 Codex CLI", error: true)
            return
        }
        let files = files(pid)
        let ctx = paperContext(p)
        let model = settings.summaryModel.isEmpty ? nil : settings.summaryModel
        let effort = settings.summaryEffort
        runJob(pid, .brief) { [weak self] rep in
            guard let self else { return }
            rep.report("读取全文", -1, nil)
            let text = await Task.detached { String(PaperText.fullText(files: files).prefix(120_000)) }.value
            rep.report("Codex 正在提炼要点…", -1, nil)
            var opts = CodexThreadOptions(model: model, baseInstructions: Prompts.briefBase, lean: true)
            opts.reasoningSummary = "none"
            let r = try await CodexService.shared.complete(Prompts.briefRequest(ctx, fullText: text), options: opts, effort: effort,
                                                           outputSchema: Prompts.briefSchema, timeout: 900)
            guard let brief = Prompts.parseBrief(r.text) else {
                throw PipelineError.aborted("Codex 返回的内容无法解析，请重试")
            }
            try JSONEncoder.pretty.encode(brief).write(to: files.summaryBrief, options: .atomic)
            self.update(pid) { q in
                q.tldr = brief.tldr
                if q.summaryStatus == .none { q.summaryUpdatedAt = Date() }
            }
            NotificationCenter.default.post(name: .paperFilesChanged, object: pid)
            await self.refreshRateLimit()
        }
    }

    func loadBrief(_ pid: String) -> BriefSummary? {
        guard let data = try? Data(contentsOf: files(pid).summaryBrief) else { return nil }
        return try? JSONDecoder().decode(BriefSummary.self, from: data)
    }

    static func extractTLDR(_ md: String) -> String? {
        let lines = md.components(separatedBy: "\n")
        guard let i = lines.firstIndex(where: { $0.contains("一句话") }) else { return nil }
        for l in lines.dropFirst(i + 1) {
            let t = l.trimmingCharacters(in: .whitespaces)
            if t.isEmpty { continue }
            if t.hasPrefix("#") { break }
            return t.replacingOccurrences(of: "**", with: "").replacingOccurrences(of: #"^[-*>]\s*"#, with: "", options: .regularExpression)
        }
        return nil
    }

    // MARK: 对话 / 标注

    func chatSession(for pid: String) -> ChatSession {
        if let s = chatSessions[pid] { return s }
        let s = ChatSession(paperId: pid, model: self)
        chatSessions[pid] = s
        return s
    }

    func annotationStore(for pid: String, doc: String) -> AnnotationStore {
        let key = "\(pid)/\(doc)"
        if let s = annotationStores[key] { return s }
        let s = AnnotationStore(url: files(pid).annotations(for: doc))
        annotationStores[key] = s
        return s
    }

    // MARK: 导出

    func bibtex(for p: Paper) -> String {
        if let s = TextFile.read(files(p.id).bibtex), !s.isEmpty { return s }
        return ArxivClient.localBibTeX(title: p.title, authors: p.authors, year: p.year, arxivId: p.arxivId, primaryCategory: p.primaryCategory)
    }

    func revealInFinder(_ pid: String) {
        let f = files(pid)
        let target = FileManager.default.fileExists(atPath: f.translatedPDF.path) ? f.translatedPDF : f.dir
        NSWorkspace.shared.activateFileViewerSelecting([target])
    }
}

extension Notification.Name {
    static let paperFilesChanged = Notification.Name("PaperReader.paperFilesChanged")
    static let paperSupplementsChanged = Notification.Name("PaperReader.paperSupplementsChanged")
    /// object 为错误信息（String）
    static let libraryWriteFailed = Notification.Name("PaperReader.libraryWriteFailed")
}

/// 简单节流器（线程安全）
final class Throttle: @unchecked Sendable {
    private let lock = NSLock()
    private var last = Date.distantPast
    let interval: TimeInterval
    init(interval: TimeInterval) { self.interval = interval }
    func ready() -> Bool {
        lock.lock(); defer { lock.unlock() }
        let now = Date()
        if now.timeIntervalSince(last) >= interval { last = now; return true }
        return false
    }
}
