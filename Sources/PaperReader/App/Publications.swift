import AppKit
import PaperCore

/// 会议 / 期刊信息。先在本机从 arXiv 备注和论文首页识别，再按设置联网补全。
/// 自动查询只针对 arXiv 论文；本地导入的论文可能还没公开，只有用户确认后才会把标题发出去
extension AppModel {
    // MARK: 自动

    /// 载入文献库后：识别还没识别过的，再查该复查的
    func updateVenues() {
        let store = self.store
        venueTask?.cancel()
        venueTask = Task { [weak self] in
            guard let self else { return }
            await self.detectVenues(self.papers.filter { $0.origin != .web && ($0.publication?.rules ?? 0) < VenueDetector.version }.map(\.id))
            guard store === self.store, !Task.isCancelled, self.settings.lookupVenues else { return }
            await self.lookUpVenues(self.papers.filter { $0.wantsVenueLookup() }.map(\.id), refreshNotes: true)
        }
    }

    /// 一篇新论文准备好之后
    func findVenue(_ pid: String) {
        Task { [weak self] in
            guard let self else { return }
            await self.detectVenues([pid])
            guard self.settings.lookupVenues, self.paper(pid)?.wantsVenueLookup() == true else { return }
            await self.lookUpVenues([pid], refreshNotes: false)
        }
    }

    /// 本机识别，不联网
    func detectVenues(_ ids: [String]) async {
        let store = self.store
        for id in ids {
            guard !Task.isCancelled, store === self.store else { return }
            guard let p = paper(id), p.origin != .web else { continue }
            let pdf = store.files(for: id).originalPDF
            let (found, read) = await Task.detached(priority: .utility) { () -> ([Venue], Bool) in
                let text = VenueDetector.firstPageText(of: pdf)
                return (VenueDetector.local(comment: p.comment, journalRef: p.journalRef, doi: p.doi, published: p.published, firstPage: text), text != nil)
            }.value
            guard store === self.store else { return }
            update(id) { p in
                var pub = p.publication ?? Publication()
                pub.applyLocal(found, complete: read)
                if p.publication != nil || pub != Publication() { p.publication = pub }
            }
        }
    }

    /// 联网查询。refreshNotes：先更新 arXiv 备注，作者常在录用后才补上“Accepted at …”
    @discardableResult
    private func lookUpVenues(_ ids: [String], refreshNotes: Bool) async -> [String] {
        let store = self.store
        guard !ids.isEmpty else { return [] }
        if refreshNotes {
            let bases = ids.compactMap { paper($0)?.arxivId }
            for start in stride(from: 0, to: bases.count, by: 50) {
                guard let list = try? await ArxivClient.fetchMetadata(bases: Array(bases[start..<min(start + 50, bases.count)])) else { break }
                guard store === self.store, !Task.isCancelled else { return [] }
                await applyNotes(list)
            }
        }
        let list = ids.compactMap { paper($0) }
        let old = Set(list.filter { $0.isOldEnoughForTitleLookup() }.map(\.id)), named = Set(list.filter { $0.venue != nil }.map(\.id))
        return await VenueLookup.run(list.map { VenueLookup.Query($0) }, crossref: { q, f in
            guard f.venues.isEmpty else { return false }
            return q.doi != nil || (!named.contains(q.id) && old.contains(q.id))
        }) { [weak self] q, f in
            await self?.apply(f, to: q.id, store: store)
        }
    }

    /// 只更新备注、期刊引用和 DOI，标题、摘要等保持和本地 PDF 一致
    private func applyNotes(_ list: [ArxivMetadata]) async {
        var changed: [String] = []
        for m in list {
            for p in papers where p.arxivId?.lowercased() == m.id.base.lowercased() && p.origin == .arxiv {
                guard (p.comment, p.journalRef, p.doi) != (m.comment ?? p.comment, m.journalRef ?? p.journalRef, m.doi ?? p.doi) else { continue }
                update(p.id) {
                    $0.comment = m.comment ?? $0.comment
                    $0.journalRef = m.journalRef ?? $0.journalRef
                    $0.doi = m.doi ?? $0.doi
                }
                changed.append(p.id)
            }
        }
        await detectVenues(changed)
    }

    private func apply(_ f: VenueLookup.Found, to pid: String, store: LibraryStore) {
        guard store === self.store else { return }
        update(pid) { p in
            var pub = p.publication ?? Publication()
            pub.merge(f.venues)
            if let c = f.citations { pub.citations = c }
            if f.answered { pub.checkedAt = Date() }
            if p.publication != nil || pub != Publication() { p.publication = pub }
        }
    }

    // MARK: 手动

    /// 用户点“查询”：所有来源都查一遍，包括 OpenReview
    func refreshVenue(_ pid: String, confirmed: Bool = false) {
        guard let p = paper(pid), !venueBusy.contains(pid) else { return }
        guard p.origin != .web else {
            toast("网页没有会议或期刊信息，可以手动填写")
            return
        }
        if p.origin == .local, p.arxivId == nil, p.doi == nil, !confirmed {
            let a = NSAlert()
            a.messageText = "要联网查询这篇本地论文吗？"
            a.informativeText = "会把标题和第一作者发给 Crossref 和 OpenReview。如果论文还没有公开，请不要查询，可以点铅笔手动填写。"
            a.addButton(withTitle: "查询")
            a.addButton(withTitle: "取消")
            let run: (NSApplication.ModalResponse) -> Void = { [weak self] r in if r == .alertFirstButtonReturn { self?.refreshVenue(pid, confirmed: true) } }
            if let w = NSApp.keyWindow { a.beginSheetModal(for: w, completionHandler: run) } else { run(a.runModal()) }
            return
        }
        venueBusy.insert(pid)
        let store = self.store
        Task { [weak self] in
            guard let self else { return }
            defer { self.venueBusy.remove(pid) }
            var problems: [String] = []
            if let base = p.arxivId {
                do { await self.applyNotes(try await ArxivClient.fetchMetadata(bases: [base])) } catch { problems.append(error.localizedDescription) }
            }
            await self.detectVenues([pid])
            guard store === self.store, let q = self.paper(pid).map({ VenueLookup.Query($0) }) else { return }
            problems += await VenueLookup.run([q], crossref: { _, _ in true }, openReview: true) { [weak self] q, f in await self?.apply(f, to: q.id, store: store) }
            guard store === self.store, let now = self.paper(pid) else { return }
            let blocked = problems.contains { $0.contains("OpenReview") }
            let page = VenueLookup.openReviewSearchPage(now.displayTitle)
            if let v = now.venue {
                self.toast(v == p.venue ? "发表信息没有变化：\(v.fullLabel)" : "发表信息：\(v.fullLabel)", symbol: "checkmark.seal.fill", detail: problems.isEmpty ? nil : problems.joined(separator: "\n"))
            } else {
                self.toast("没有查到正式发表的记录", symbol: "seal", detail: problems.isEmpty ? "查过 arXiv 备注、论文首页、OpenAlex、Crossref 和 OpenReview" : problems.joined(separator: "\n"),
                           actionLabel: blocked ? "去 OpenReview 搜" : nil, action: blocked ? { NSWorkspace.shared.open(page) } : nil)
            }
        }
    }

    /// 选中多篇一起查（只查 arXiv 论文；OpenReview 只在单篇查询时用）
    func refreshVenues(_ ids: Set<String>) {
        if ids.count == 1, let id = ids.first { return refreshVenue(id) }
        let list = papers.filter { ids.contains($0.id) && $0.origin == .arxiv && !venueBusy.contains($0.id) }.map(\.id)
        guard !list.isEmpty else {
            toast("所选论文都不是 arXiv 论文，请逐篇查询")
            return
        }
        venueBusy.formUnion(list)
        let store = self.store
        Task { [weak self] in
            guard let self else { return }
            let problems = await self.lookUpVenues(list, refreshNotes: true)
            self.venueBusy.subtract(list)
            guard store === self.store else { return }
            let n = list.filter { self.paper($0)?.venue != nil }.count
            self.toast("查询了 \(list.count) 篇，\(n) 篇有会议或期刊", symbol: "checkmark.seal.fill", detail: problems.isEmpty ? nil : problems.joined(separator: "\n"))
        }
    }

    /// 手动填写；nil = 按预印本显示
    func setVenue(_ pid: String, _ v: Venue?) {
        update(pid) { p in
            var pub = p.publication ?? Publication()
            pub.setManually(v)
            p.publication = pub
        }
    }

    /// 把“其他版本”里的一条设为主要出处
    func promoteVenue(_ pid: String, _ v: Venue) { setVenue(pid, v) }

    func restoreVenue(_ pid: String) {
        update(pid) { p in
            guard var pub = p.publication else { return }
            pub.restoreAutomatic()
            pub.rules = 0
            p.publication = pub
        }
        Task { await detectVenues([pid]) }
    }
}
