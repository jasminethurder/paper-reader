import SwiftUI
import UniformTypeIdentifiers
import PaperCore

struct PaperListView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        let papers = model.visiblePapers
        List(selection: $model.selection) {
            ForEach(papers) { p in
                PaperRow(paper: p)
                    .tag(p.id)
                    .draggable(p.id)
                    .contextMenu { PaperContextMenu(ids: model.selection.contains(p.id) ? model.selection : [p.id]) }
            }
        }
        .listStyle(.inset)
        .alternatingRowBackgrounds(.disabled)
        .navigationTitle(title)
        .navigationSubtitle("\(papers.count) 篇")
        .searchable(text: $model.searchText, placement: .toolbar, prompt: "搜索标题、作者、标签、摘要")
        .toolbar {
            ToolbarItemGroup {
                Menu {
                    Picker("排序", selection: $model.sort) {
                        ForEach(PaperSort.allCases) { Text($0.label).tag($0) }
                    }
                    .pickerStyle(.inline)
                } label: {
                    Label("排序", systemImage: "arrow.up.arrow.down")
                }
                .help("排序方式")
                Button {
                    model.addSheetPrefill = ""
                    model.showAddSheet = true
                } label: {
                    Label("添加论文", systemImage: "plus")
                }
                .help("添加 arXiv 论文（⌘N）")
            }
        }
        .overlay {
            if !model.libraryLoaded {
                ProgressView("正在加载文献库…").controlSize(.small)
            } else if papers.isEmpty {
                ContentUnavailableView {
                    Label(model.searchText.isEmpty ? "这里还没有论文" : "没有找到匹配的论文", systemImage: model.searchText.isEmpty ? "tray" : "magnifyingglass")
                } description: {
                    Text(model.searchText.isEmpty ? "点右上角 ＋ 粘贴 arXiv 链接，或把 PDF / LaTeX 工程拖进窗口" : "试试其他关键词")
                }
            }
        }
        .onDeleteCommand { model.requestDelete(model.selection) }
        .splitGrip(.leading, width: 4)
        .splitGrip(.trailing, width: 7)
        .onChange(of: model.selection) { old, new in
            // 离开的论文：此时才把“待读”改成“在读”（避免在“待读”列表里一点就消失）
            for id in old where !new.contains(id) { model.commitOpened(id) }
            if new.count == 1, let id = new.first { model.markOpened(id) }
        }
    }

    var title: String {
        switch model.sidebar ?? .all {
        case .all: return "全部论文"
        case .recent: return "最近阅读"
        case .starred: return "收藏"
        case .translated: return "已翻译"
        case .status(let s): return s.label
        case .collection(let c): return model.index.collections.first { $0.id == c }?.name ?? "分类"
        case .tag(let t): return "#\(t)"
        }
    }

}

struct PaperRow: View {
    @Environment(AppModel.self) private var model
    let paper: Paper

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: paper.status.symbol)
                    .font(.system(size: 9))
                    .foregroundStyle(paper.status == .finished ? .green : (paper.status == .reading ? Palette.accent : .secondary.opacity(0.6)))
                Text(paper.displayTitle)
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(2)
                    .foregroundStyle(.primary)
                Spacer(minLength: 0)
                if paper.starred {
                    Image(systemName: "star.fill").font(.system(size: 10)).foregroundStyle(.yellow)
                }
            }
            if let zh = paper.titleZh, !zh.isEmpty {
                Text(zh).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(2).padding(.leading, 15)
            }
            Text(paper.authorsShort).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1).padding(.leading, 15)
            if let tldr = paper.tldr {
                Text(tldr).font(.system(size: 11)).foregroundStyle(.tertiary).lineLimit(2).padding(.leading, 15)
            }
            // 栏宽不够时依次精简：全部标签 → 年份与分类 → 只保留状态图标
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 5) {
                    if let y = paper.year { Chip(text: String(y)) }
                    if let c = paper.primaryCategory { Chip(text: c, color: Palette.accent) }
                    ForEach(paper.tags.prefix(3), id: \.self) { t in
                        Chip(text: t, color: Palette.tagColor(t, custom: model.index.tagColors))
                    }
                    Spacer(minLength: 0)
                    statusBadges
                }
                HStack(spacing: 5) {
                    if let y = paper.year { Chip(text: String(y)) }
                    if let c = paper.primaryCategory { Chip(text: c, color: Palette.accent) }
                    Spacer(minLength: 0)
                    statusBadges
                }
                HStack(spacing: 5) {
                    Spacer(minLength: 0)
                    statusBadges
                }
            }
            .padding(.leading, 15)
            if let job = model.job(paper.id, .translate) ?? model.job(paper.id, .download) ?? model.job(paper.id, .summary) {
                HStack(spacing: 6) {
                    if job.progress >= 0 {
                        ProgressView(value: job.progress).controlSize(.small)
                    } else {
                        ProgressView().progressViewStyle(.linear).controlSize(.small)
                    }
                    Text(job.detail ?? job.stage).font(.system(size: 10)).foregroundStyle(.secondary).lineLimit(1)
                }
                .padding(.leading, 15)
                .transition(.opacity)
            }
        }
        .padding(.vertical, 5)
        .animation(.snappy, value: model.job(paper.id, .translate)?.progress)
    }

    @ViewBuilder
    var statusBadges: some View {
        HStack(spacing: 4) {
            if paper.translation.status == .done {
                Image(systemName: paper.translation.hasPDF ? "character.book.closed.zh" : "text.justify.leading")
                    .help(paper.translation.hasPDF ? "已生成中文 PDF" : "已生成双语对照")
            } else if paper.translation.status == .failed {
                Image(systemName: "exclamationmark.triangle").foregroundStyle(.orange).help(paper.translation.error ?? "翻译失败")
            }
            if paper.summaryStatus == .done {
                Image(systemName: "sparkles").help("已生成 AI 精读")
            }
        }
        .font(.system(size: 10.5))
        .foregroundStyle(.secondary)
    }
}

struct PaperContextMenu: View {
    @Environment(AppModel.self) private var model
    let ids: Set<String>

    var body: some View {
        let single = ids.count == 1 ? model.paper(ids.first) : nil
        if let p = single {
            let files = model.files(p.id)
            Button("附加补充材料…") { attachSupplementPanel(model, paperId: p.id) }
                .disabled(!FileManager.default.fileExists(atPath: files.originalPDF.path))
            Divider()
            Button(p.translation.status == .done ? "重新翻译" : "翻译为中文") { model.translate(p.id, fresh: p.translation.status == .done) }
            Button("AI 精读总结") { model.summarize(p.id) }
            Divider()
        }
        Menu("阅读状态") {
            ForEach(ReadingStatus.allCases) { s in
                Button(s.label) { for id in ids { model.update(id) { $0.status = s } } }
            }
        }
        Menu("加入分类") {
            ForEach(model.index.collections) { c in
                let allIn = ids.allSatisfy { model.paper($0)?.collections.contains(c.id) == true }
                Button { model.toggleCollection(c.id, for: ids) } label: {
                    if allIn { Label(c.name, systemImage: "checkmark") } else { Text(c.name) }
                }
            }
        }
        Button(single?.starred == true ? "取消收藏" : "收藏") {
            let target = !(single?.starred ?? false)
            for id in ids { model.update(id) { $0.starred = target } }
        }
        if let p = single {
            Divider()
            Button("复制 BibTeX") { copyToPasteboard(model.bibtex(for: p)); model.toast("已复制 BibTeX") }
            if let a = p.arxiv {
                Button("复制 arXiv 链接") { copyToPasteboard(a.absURL.absoluteString) }
                Button("在浏览器中打开") { NSWorkspace.shared.open(a.absURL) }
            }
            Button("在 Finder 中显示") { model.revealInFinder(p.id) }
        }
        Divider()
        Button("移到废纸篓…", role: .destructive) { model.requestDelete(ids) }
    }
}
