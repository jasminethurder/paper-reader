import SwiftUI
import UniformTypeIdentifiers
import PaperCore

struct PaperListView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow
    @State private var showFilter = false
    @State private var savingSmart = false
    /// 收起的分组（每行一个）
    @AppStorage("list.collapsedGroups") private var collapsedRaw = ""

    var collapsedGroups: Set<String> { Set(collapsedRaw.split(separator: "\n").map(String.init)) }
    var folderScope: String? { if case .collection(let c) = model.sidebar { return c } else { return nil } }

    func rows(_ papers: [Paper]) -> some View {
        ForEach(papers) { p in
            PaperRow(paper: p)
                .tag(p.id)
                .draggable(p.id)
        }
    }

    var body: some View {
        @Bindable var model = model
        let papers = model.visiblePapers
        let groups = model.grouping.groups(papers, index: model.index, scope: folderScope)
        // 只有一组（例如还没有归类）时不显示分组标题
        let grouped = model.grouping != .none && groups.count > 1
        List(selection: $model.selection) {
            if grouped {
                ForEach(groups) { g in
                    Section {
                        if !collapsedGroups.contains(g.id) { rows(g.papers) }
                    } header: {
                        GroupHeader(group: g, collapsed: collapsedGroups.contains(g.id), droppable: model.grouping == .folder) {
                            withAnimation(.snappy(duration: 0.2)) {
                                collapsedRaw = collapsedGroups.symmetricDifference([g.id]).sorted().joined(separator: "\n")
                            }
                        }
                    }
                }
            } else {
                rows(papers)
            }
        }
        // 右键菜单；双击在新窗口中打开
        .contextMenu(forSelectionType: String.self, menu: { ids in
            if !ids.isEmpty { PaperContextMenu(ids: ids) }
        }, primaryAction: { ids in
            for id in ids.sorted().prefix(4) { openWindow(id: "paper", value: id) }
        })
        .listStyle(.inset)
        .alternatingRowBackgrounds(.disabled)
        .navigationTitle(title)
        .navigationSubtitle(model.filter.isEmpty ? "\(papers.count) 篇" : "\(papers.count) 篇 · 已筛选")
        .searchable(text: $model.searchText, placement: .toolbar, prompt: "搜索标题、作者、标签、摘要")
        .toolbar {
            ToolbarItemGroup {
                Menu {
                    Picker("排序", selection: $model.sort) {
                        ForEach(PaperSort.allCases) { Text($0.label).tag($0) }
                    }
                    .pickerStyle(.inline)
                    Picker("分组", selection: $model.grouping) {
                        ForEach(PaperGrouping.allCases) { Text($0.label).tag($0) }
                    }
                    .pickerStyle(.inline)
                } label: {
                    Label("排序与分组", systemImage: "arrow.up.arrow.down")
                }
                .help("排序与分组")
                Button { showFilter.toggle() } label: {
                    Label("筛选", systemImage: model.filter.isEmpty ? "line.3.horizontal.decrease.circle" : "line.3.horizontal.decrease.circle.fill")
                }
                .help(model.filter.isEmpty ? "按年份、状态、翻译、评分筛选" : "筛选：" + model.filter.summary.joined(separator: "，"))
                .popover(isPresented: $showFilter, arrowEdge: .bottom) {
                    FilterPopover(onSaveSmart: { showFilter = false; savingSmart = true }).environment(model)
                }
                Button {
                    model.addSheetPrefill = ""
                    model.showAddSheet = true
                } label: {
                    Label("添加论文", systemImage: "plus")
                }
                .help("添加 arXiv 论文（⌘N）")
            }
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            VStack(spacing: 0) {
                if !model.filter.isEmpty { FilterBar().environment(model) }
                // 看“未归类”时直接给出入口
                if model.sidebar == .unfiled, !papers.isEmpty {
                    HStack {
                        Text("这些论文还没有放进文件夹").font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                        Spacer()
                        Button { model.organize = OrganizeRequest(paperIds: papers.map(\.id)) } label: { Label("自动归类…", systemImage: "wand.and.stars") }
                            .controlSize(.small)
                    }
                    .padding(.horizontal, 12).padding(.vertical, 6)
                    .background(.bar)
                }
            }
        }
        .sheet(isPresented: $savingSmart) {
            RenameSheet(title: "存为智能分类", initial: suggestedSmartName) { name in
                let n = name.trimmingCharacters(in: .whitespaces)
                model.addSmartCollection(name: n.isEmpty ? suggestedSmartName : n, query: model.searchText, filter: model.filter)
            }
        }
        .overlay {
            if !model.libraryLoaded {
                ProgressView("正在加载文献库…").controlSize(.small)
            } else if papers.isEmpty {
                let narrowed = !model.searchText.isEmpty || !model.filter.isEmpty
                ContentUnavailableView {
                    Label(narrowed ? "没有找到匹配的论文" : "这里还没有论文", systemImage: narrowed ? "magnifyingglass" : "tray")
                } description: {
                    Text(narrowed ? "试试其他关键词，或放宽筛选条件" : "点右上角 ＋ 粘贴 arXiv 链接，或把 PDF / LaTeX 工程拖进窗口")
                } actions: {
                    if !model.filter.isEmpty { Button("清除筛选") { model.filter = PaperFilter() } }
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
        case .unfiled: return "未归类"
        case .collection(let c): return model.index.collections.first { $0.id == c }?.name ?? "文件夹"
        case .tag(let t): return "#\(t)"
        case .smart(let id): return model.index.smartCollections.first { $0.id == id }?.name ?? "智能分类"
        case .topic(let id): return model.radar.topic(id)?.name ?? "领域追踪"
        }
    }

    var suggestedSmartName: String {
        let parts = (model.searchText.trimmingCharacters(in: .whitespaces).isEmpty ? [] : ["“\(model.searchText.trimmingCharacters(in: .whitespaces))”"]) + model.filter.summary
        return parts.isEmpty ? "智能分类" : parts.joined(separator: " · ")
    }
}

/// 列表里的分组标题：点一下收起 / 展开；按文件夹分组时可以把论文拖上来
struct GroupHeader: View {
    @Environment(AppModel.self) private var model
    let group: PaperGroup
    let collapsed: Bool
    let droppable: Bool
    let toggle: () -> Void
    @State private var targeted = false

    var body: some View {
        Button(action: toggle) {
            HStack(spacing: 6) {
                Image(systemName: "chevron.right")
                    .font(.system(size: 9, weight: .bold))
                    .rotationEffect(.degrees(collapsed ? 0 : 90))
                    .foregroundStyle(.secondary)
                Image(systemName: group.icon)
                    .font(.system(size: 11))
                    .foregroundStyle(group.colorHex.map { Color(hex: $0) } ?? Color.secondary)
                Text(group.title).font(.system(size: 12, weight: .semibold)).lineLimit(1)
                Text("\(group.papers.count)").font(.system(size: 11)).foregroundStyle(.secondary).monospacedDigit()
                Spacer(minLength: 0)
            }
            .padding(.vertical, 3)
            .padding(.horizontal, 4)
            .background(targeted ? Palette.accent.opacity(0.18) : .clear, in: RoundedRectangle(cornerRadius: 6))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(collapsed ? "展开" : "收起")
        .dropDestination(for: String.self) { ids, _ in
            droppable && model.dropPapers(ids, on: group.folderId)
        } isTargeted: { targeted = $0 && droppable }
    }
}

/// “移到文件夹”菜单的内容
struct MoveToFolderItems: View {
    @Environment(AppModel.self) private var model
    let ids: Set<String>

    var body: some View {
        ForEach(model.index.folderTree()) { r in
            let here = ids.allSatisfy { model.paper($0)?.collections == [r.id] }
            Button { model.movePapers(ids, to: r.id) } label: {
                if here { Label(model.index.folderPath(r.id), systemImage: "checkmark") } else { Text(model.index.folderPath(r.id)) }
            }
        }
        Divider()
        Button("未归类") { model.movePapers(ids, to: nil) }
            .disabled(ids.allSatisfy { model.paper($0)?.collections.isEmpty == true })
        Button("新建文件夹…") { model.folderDraft = FolderDraft(paperIds: ids) }
    }
}

/// 筛选条件
struct FilterPopover: View {
    @Environment(AppModel.self) private var model
    var onSaveSmart: () -> Void

    var body: some View {
        @Bindable var model = model
        let years = model.availableYears
        VStack(alignment: .leading, spacing: 12) {
            Text("筛选").font(.headline)
            Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 10) {
                GridRow {
                    Text("年份").foregroundStyle(.secondary)
                    HStack(spacing: 6) {
                        Picker("", selection: $model.filter.yearFrom) {
                            Text("不限").tag(Int?.none)
                            ForEach(years, id: \.self) { Text(String($0)).tag(Int?.some($0)) }
                        }
                        .labelsHidden().frame(width: 84)
                        Text("至")
                        Picker("", selection: $model.filter.yearTo) {
                            Text("不限").tag(Int?.none)
                            ForEach(years, id: \.self) { Text(String($0)).tag(Int?.some($0)) }
                        }
                        .labelsHidden().frame(width: 84)
                    }
                }
                GridRow {
                    Text("状态").foregroundStyle(.secondary)
                    HStack(spacing: 4) {
                        ForEach(ReadingStatus.allCases) { st in
                            Toggle(st.label, isOn: Binding(
                                get: { model.filter.statuses.contains(st) },
                                set: { on in if on { model.filter.statuses.insert(st) } else { model.filter.statuses.remove(st) } }))
                            .toggleStyle(.button)
                        }
                    }
                }
                GridRow {
                    Text("翻译").foregroundStyle(.secondary)
                    Picker("", selection: $model.filter.translated) {
                        Text("全部").tag(PaperFilter.Translated.any)
                        Text("已翻译").tag(PaperFilter.Translated.yes)
                        Text("未翻译").tag(PaperFilter.Translated.no)
                    }
                    .pickerStyle(.segmented).labelsHidden().frame(width: 200)
                }
                GridRow {
                    Text("评分").foregroundStyle(.secondary)
                    HStack(spacing: 3) {
                        ForEach(1...5, id: \.self) { i in
                            Image(systemName: i <= model.filter.minRating ? "star.fill" : "star")
                                .foregroundStyle(i <= model.filter.minRating ? Color.orange : Color.secondary.opacity(0.5))
                                .onTapGesture { model.filter.minRating = model.filter.minRating == i ? 0 : i }
                        }
                        Text(model.filter.minRating > 0 ? "及以上" : "不限").font(.system(size: 11)).foregroundStyle(.secondary).padding(.leading, 4)
                    }
                }
                GridRow {
                    Text("其他").foregroundStyle(.secondary)
                    Toggle("只看收藏", isOn: $model.filter.starredOnly)
                }
            }
            .font(.system(size: 12.5))
            Divider()
            HStack {
                Button("清除") { model.filter = PaperFilter() }.disabled(model.filter.isEmpty)
                Spacer()
                Button("存为智能分类…", action: onSaveSmart)
                    .disabled(model.filter.isEmpty && model.searchText.trimmingCharacters(in: .whitespaces).isEmpty)
                    .help("把当前的搜索词和筛选条件保存到侧边栏，论文变化时自动更新")
            }
            .controlSize(.small)
        }
        .padding(16)
        .frame(width: 340)
    }
}

/// 列表上方的筛选摘要
struct FilterBar: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "line.3.horizontal.decrease").font(.system(size: 10)).foregroundStyle(.secondary)
            Text(model.filter.summary.joined(separator: " · ")).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
            Spacer()
            Button("清除") { model.filter = PaperFilter() }.buttonStyle(.borderless).controlSize(.small)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 5)
        .background(.bar)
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
            if let pos = model.queuePosition(paper.id) {
                Label("排队 #\(pos)", systemImage: "hourglass").labelStyle(.titleAndIcon).help("等待翻译")
            }
            if let prog = paper.readProgress, prog >= 0.01, paper.status != .finished {
                HStack(spacing: 3) {
                    ProgressRing(value: prog)
                    Text("\(Int((prog * 100).rounded()))%").monospacedDigit()
                }
                .help("读到 \(Int((prog * 100).rounded()))%")
            }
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
    @Environment(\.openWindow) private var openWindow
    let ids: Set<String>

    var body: some View {
        let single = ids.count == 1 ? model.paper(ids.first) : nil
        Button(ids.count == 1 ? "在新窗口中打开" : "在新窗口中打开（\(min(ids.count, 4)) 篇）") {
            for id in ids.sorted().prefix(4) { openWindow(id: "paper", value: id) }
        }
        Divider()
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
        Menu("移到文件夹") { MoveToFolderItems(ids: ids) }
        if ids.count > 1 { Button("自动归类所选的 \(ids.count) 篇…") { model.organize = OrganizeRequest(paperIds: ids.sorted()) } }
        Menu("同时放入") {
            ForEach(model.index.folderTree()) { r in
                let allIn = ids.allSatisfy { model.paper($0)?.collections.contains(r.id) == true }
                Button { model.toggleCollection(r.id, for: ids) } label: {
                    if allIn { Label(model.index.folderPath(r.id), systemImage: "checkmark") } else { Text(model.index.folderPath(r.id)) }
                }
            }
        }
        .disabled(model.index.collections.isEmpty)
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
            } else if let s = p.sourceURL, let u = URL(string: s) {
                Button("复制网页链接") { copyToPasteboard(s) }
                Button("在浏览器中打开") { NSWorkspace.shared.open(u) }
            }
            Button("在 Finder 中显示") { model.revealInFinder(p.id) }
        }
        Divider()
        Button("移到废纸篓…", role: .destructive) { model.requestDelete(ids) }
    }
}
