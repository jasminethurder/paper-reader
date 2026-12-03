import Foundation
import PaperCore

/// 文献库里谁引用了谁。读一遍每篇的参考文献，结果存在应用自己的目录里，下次很快；全部在本机完成
@Observable
@MainActor
final class LibraryLinks {
    /// 论文 → 它引用的、库里也有的论文
    private(set) var references: [String: Set<String>] = [:]
    /// 正在读第几篇 / 共几篇；空闲时为 nil
    private(set) var progress: (done: Int, total: Int)?
    private(set) var ready = false
    @ObservationIgnored private var key: Int?
    @ObservationIgnored private var task: Task<Void, Never>?

    /// 论文增减、标题变了、下载好了才重新算
    func refresh(_ model: AppModel) {
        var h = Hasher()
        for p in model.papers { h.combine(p.id); h.combine(p.title); h.combine(model.isRunning(p.id, .download)) }
        let k = h.finalize()
        guard model.libraryLoaded, k != key else { return }
        key = k
        task?.cancel()
        let papers = model.papers, store = model.store
        let cache = AppPaths.supportDirectory.appendingPathComponent("references", isDirectory: true)
        progress = (0, papers.count)
        task = Task { [weak self] in
            let index = TitleIndex(papers)
            var out: [String: Set<String>] = [:], done = 0
            await withTaskGroup(of: (String, Set<String>).self) { group in
                var next = papers.makeIterator()
                func add() {
                    guard let p = next.next() else { return }
                    group.addTask(priority: .utility) {
                        if Task.isCancelled { return (p.id, []) }
                        let d = ReferenceText.digest(p.id, files: store.files(for: p.id), cache: cache)
                        return (p.id, d.map { index.matches($0, excluding: p.id) } ?? [])
                    }
                }
                for _ in 0..<4 { add() }
                for await (id, refs) in group {
                    out[id] = refs
                    done += 1
                    if Task.isCancelled { group.cancelAll(); return }
                    if done % 4 == 0 { self?.progress = (done, papers.count) }
                    add()
                }
            }
            guard !Task.isCancelled, let self else { return }
            references = out
            progress = nil
            ready = true
        }
    }
}
