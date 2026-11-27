import SwiftUI
import PaperCore

struct SidebarView: View {
    @Environment(AppModel.self) private var model
    @State private var editing: PaperCollection?
    @State private var creating = false
    @State private var renamingTag: String?
    @State private var renamingSmart: SmartCollection?

    var body: some View {
        @Bindable var model = model
        // 一次遍历算出所有数量（以前每一行各遍历一遍全部论文）
        let counts = model.sidebarCounts()
        let tags = counts.tag.keys.sorted()
        List(selection: $model.sidebar) {
            Section("文献库") {
                row(.all, "全部论文", "books.vertical", counts)
                row(.recent, "最近阅读", "clock", counts)
                row(.starred, "收藏", "star", counts)
                row(.translated, "已翻译", "character.book.closed.zh", counts)
            }
            Section {
                ForEach(model.radar.topics) { t in
                    TopicSidebarRow(topic: t).tag(SidebarItem.topic(t.id))
                }
                .onMove { from, to in model.radar.move(from: from, to: to) }
            } header: {
                HStack {
                    Text("领域追踪")
                    Spacer()
                    Menu {
                        Button("新建方向…") { model.radar.newTopic() }
                        Button("全部搜索近期精选") { model.radar.refreshAll() }
                            .disabled(model.radar.topics.isEmpty)
                        if model.radar.missingDefaults {
                            Divider()
                            Button("恢复默认方向") { model.radar.restoreDefaults() }
                        }
                    } label: {
                        Image(systemName: "plus")
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .help("新建方向、全部更新")
                }
            }
            Section("阅读状态") {
                ForEach(ReadingStatus.allCases) { s in
                    row(.status(s), s.label, s.symbol, counts)
                }
            }
            Section {
                ForEach(model.index.collections.sorted { $0.order < $1.order }) { c in
                    collectionRow(c, count: counts[.collection(c.id)])
                }
                .onMove { from, to in model.moveCollections(from: from, to: to) }
            } header: {
                HStack {
                    Text("分类")
                    Spacer()
                    Button { creating = true } label: { Image(systemName: "plus") }
                        .buttonStyle(.borderless)
                        .help("新建分类")
                }
            }
            if !model.index.smartCollections.isEmpty {
                Section("智能分类") {
                    ForEach(model.index.smartCollections) { sc in
                        Label(sc.name, systemImage: sc.icon)
                            .badge(counts[.smart(sc.id)])
                            .tag(SidebarItem.smart(sc.id))
                            .help(smartHelp(sc))
                            .contextMenu {
                                Button("重命名…") { renamingSmart = sc }
                                Button("用当前搜索与筛选更新") {
                                    var u = sc
                                    u.query = model.searchText
                                    u.filter = model.filter
                                    model.updateSmartCollection(u)
                                    model.searchText = ""
                                    model.filter = PaperFilter()
                                }
                                .disabled(model.searchText.trimmingCharacters(in: .whitespaces).isEmpty && model.filter.isEmpty)
                                Divider()
                                Button("删除智能分类", role: .destructive) { model.deleteSmartCollection(sc.id) }
                            }
                    }
                }
            }
            if !tags.isEmpty {
                Section("标签") {
                    ForEach(tags, id: \.self) { t in
                        Label {
                            Text(t)
                        } icon: {
                            Circle().fill(Palette.tagColor(t, custom: model.index.tagColors)).frame(width: 8, height: 8)
                        }
                        .badge(counts[.tag(t)])
                        .tag(SidebarItem.tag(t))
                        .contextMenu {
                            Button("重命名…") { renamingTag = t }
                            Menu("颜色") {
                                ForEach(Palette.tagColors, id: \.self) { hex in
                                    Button { model.index.tagColors[t] = hex; model.store.saveIndex(model.index) } label: {
                                        Label(hex, systemImage: "circle.fill")
                                    }
                                }
                            }
                        }
                        .dropDestination(for: String.self) { ids, _ in
                            model.addTag(t, to: Set(ids)); return true
                        }
                    }
                }
            }
        }
        .listStyle(.sidebar)
        .safeAreaInset(edge: .bottom) { SidebarFooter() }
        .splitGrip(.trailing, width: 7)
        .sheet(item: Binding(get: { model.radar.editing }, set: { model.radar.editing = $0 })) { t in
            TopicEditor(topic: t, isNew: model.radar.editingIsNew) { model.radar.save($0) }
        }
        .sheet(item: $editing) { c in
            CollectionEditor(collection: c) { model.updateCollection($0) }
        }
        .sheet(isPresented: $creating) {
            CollectionEditor(collection: PaperCollection(name: "", icon: "folder", colorHex: Palette.collectionColors.randomElement()!)) { c in
                model.addCollection(name: c.name, icon: c.icon, color: c.colorHex)
            }
        }
        .sheet(item: Binding(get: { renamingTag.map { IdentifiedString(value: $0) } }, set: { renamingTag = $0?.value })) { t in
            RenameSheet(title: "重命名标签", initial: t.value) { model.renameTag(t.value, to: $0) }
        }
        .sheet(item: $renamingSmart) { sc in
            RenameSheet(title: "重命名智能分类", initial: sc.name) { name in
                var u = sc
                u.name = name.trimmingCharacters(in: .whitespaces).isEmpty ? sc.name : name
                model.updateSmartCollection(u)
            }
        }
    }

    func smartHelp(_ sc: SmartCollection) -> String {
        let parts = (sc.query.trimmingCharacters(in: .whitespaces).isEmpty ? [] : ["搜索“\(sc.query)”"]) + sc.filter.summary
        return parts.isEmpty ? "全部论文" : parts.joined(separator: " · ")
    }

    func row(_ item: SidebarItem, _ title: String, _ symbol: String, _ counts: SidebarCounts) -> some View {
        Label(title, systemImage: symbol)
            .badge(counts[item])
            .tag(item)
    }

    func collectionRow(_ c: PaperCollection, count: Int) -> some View {
        Label {
            Text(c.name)
        } icon: {
            Image(systemName: c.icon).foregroundStyle(Color(hex: c.colorHex))
        }
        .badge(count)
        .tag(SidebarItem.collection(c.id))
        .contextMenu {
            Button("编辑…") { editing = c }
            Button("删除分类", role: .destructive) { model.deleteCollection(c.id) }
        }
        .dropDestination(for: String.self) { ids, _ in
            for id in ids where model.paper(id)?.collections.contains(c.id) == false {
                model.update(id) { $0.collections.append(c.id) }
            }
            model.toast("已加入「\(c.name)」")
            return true
        }
    }
}

struct IdentifiedString: Identifiable { let value: String; var id: String { value } }

struct SidebarFooter: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openSettings) private var openSettings
    @State private var showJobs = false

    var body: some View {
        VStack(spacing: 6) {
            if !model.activeJobs.isEmpty || !model.translationQueue.isEmpty || !model.failures.isEmpty {
                Button { showJobs.toggle() } label: {
                    HStack(spacing: 6) {
                        if !model.activeJobs.isEmpty {
                            ProgressView().controlSize(.mini)
                        } else if !model.failures.isEmpty {
                            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange).font(.system(size: 10))
                        } else {
                            Image(systemName: model.queuePaused ? "pause.circle" : "hourglass").font(.system(size: 10))
                        }
                        Text(footerSummary).font(.system(size: 11.5)).lineLimit(1)
                        Spacer()
                        Image(systemName: "chevron.up").font(.system(size: 9))
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("任务中心")
                .popover(isPresented: $showJobs, arrowEdge: .trailing) { JobsPopover().environment(model) }
            }
            HStack(spacing: 6) {
                Circle().fill(statusColor).frame(width: 7, height: 7)
                Text(statusText).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                Spacer()
                if let rl = model.rateLimit {
                    Text("额度 \(Int(rl.usedPercent))%")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(rl.usedPercent > 85 ? .orange : .secondary)
                        .help(rl.resetsAt.map { "Codex 用量（本周期已用 \(Int(rl.usedPercent))%），\($0.relativeString)重置" } ?? "Codex 用量")
                }
                Button { openSettings() } label: { Image(systemName: "gearshape") }
                    .buttonStyle(.borderless)
                    .help("设置")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.bar)
    }

    var footerSummary: String {
        var parts: [String] = []
        if !model.activeJobs.isEmpty { parts.append("\(model.activeJobs.count) 个进行中") }
        if !model.translationQueue.isEmpty { parts.append("\(model.translationQueue.count) 篇排队" + (model.queuePaused ? "（已暂停）" : "")) }
        if !model.failures.isEmpty { parts.append("\(model.failures.count) 个失败") }
        return parts.joined(separator: " · ")
    }

    var statusColor: Color {
        switch model.codexState {
        case .ready: return .green
        case .checking: return .yellow
        default: return .orange
        }
    }

    var statusText: String {
        switch model.codexState {
        case .ready: return "Codex 已连接"
        case .checking: return "正在连接 Codex…"
        case .missing: return "未找到 Codex"
        case .error: return "Codex 连接失败"
        }
    }
}

/// 任务中心：进行中、排队、失败
struct JobsPopover: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if !model.activeJobs.isEmpty {
                    section("进行中")
                    ForEach(model.activeJobs) { j in
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Image(systemName: j.kind.symbol).foregroundStyle(Palette.accent)
                                title(j.paperId)
                                Spacer()
                                Button { model.cancelJob(j.paperId, j.kind) } label: { Image(systemName: "xmark.circle.fill") }
                                    .buttonStyle(.borderless).foregroundStyle(.secondary).help("取消")
                            }
                            if j.progress >= 0 { ProgressView(value: j.progress) } else { ProgressView().progressViewStyle(.linear) }
                            Text([j.stage, j.detail].compactMap { $0 }.joined(separator: " · ")).font(.system(size: 11)).foregroundStyle(.secondary)
                        }
                    }
                }
                if !model.translationQueue.isEmpty || model.queuePaused {
                    HStack {
                        section(model.queuePaused ? "翻译队列（已暂停）" : "翻译队列")
                        Spacer()
                        if model.queuePaused {
                            Button("继续") { model.resumeQueue() }
                        } else {
                            Menu("暂停") {
                                Button("暂停（正在翻译的继续完成）") { model.pauseQueue(interrupt: false) }
                                Button("暂停并中断正在翻译的") { model.pauseQueue(interrupt: true) }
                            }
                            .fixedSize()
                        }
                    }
                    .controlSize(.small)
                    if model.translationQueue.isEmpty {
                        Text("队列为空").font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                    ForEach(Array(model.translationQueue.enumerated()), id: \.element.id) { k, q in
                        HStack(spacing: 6) {
                            Text("\(k + 1)").font(.system(size: 10.5).monospacedDigit()).foregroundStyle(.tertiary).frame(width: 16)
                            title(q.paperId)
                            if q.fresh { Text("重译").font(.system(size: 10)).foregroundStyle(.secondary) }
                            Spacer()
                            Menu {
                                Button("立即开始") { model.startQueuedNow(q.paperId) }
                                Button("移到最前") { model.moveToFront(q.paperId) }.disabled(k == 0)
                                Divider()
                                Button("移出队列") { model.dequeue(q.paperId) }
                            } label: { Image(systemName: "ellipsis.circle") }
                            .menuStyle(.borderlessButton).fixedSize()
                        }
                    }
                    Text("同时最多翻译 \(model.settings.maxConcurrentTranslations) 篇，可在设置 → 翻译中调整").font(.system(size: 10.5)).foregroundStyle(.tertiary)
                }
                if !model.failures.isEmpty {
                    HStack {
                        section("最近失败")
                        Spacer()
                        Button("全部重试") { for f in model.failures where f.retry != nil { model.retry(f) } }
                        Button("清除") { model.clearFailures() }
                    }
                    .controlSize(.small)
                    ForEach(model.failures) { f in
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 6) {
                                Image(systemName: f.kind.symbol).foregroundStyle(.orange)
                                title(f.paperId)
                                Spacer()
                                if f.retry != nil {
                                    Button("重试") { model.retry(f) }.controlSize(.small)
                                }
                            }
                            Text("\(f.label)失败 · \(f.date.relativeString)：\(f.message)")
                                .font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(4).textSelection(.enabled)
                                .contextMenu { Button("复制错误信息") { copyToPasteboard(f.message) } }
                        }
                    }
                }
                if model.activeJobs.isEmpty && model.translationQueue.isEmpty && model.failures.isEmpty && !model.queuePaused {
                    Text("没有任务").foregroundStyle(.secondary)
                }
            }
            .padding(14)
        }
        .frame(width: 360)
        .frame(maxHeight: 520)
        .fixedSize(horizontal: false, vertical: true)
    }

    func section(_ t: String) -> some View {
        Text(t).font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary)
    }

    func title(_ pid: String) -> some View {
        Button { model.selection = [pid] } label: {
            Text(model.paper(pid)?.displayTitle ?? pid).lineLimit(1).font(.system(size: 12, weight: .medium))
        }
        .buttonStyle(.plain)
        .help("在列表中选中")
    }
}

struct CollectionEditor: View {
    @State var collection: PaperCollection
    var onSave: (PaperCollection) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(collection.name.isEmpty ? "新建分类" : "编辑分类").font(.headline)
            TextField("名称", text: $collection.name).textFieldStyle(.roundedBorder)
            Text("图标").font(.subheadline).foregroundStyle(.secondary)
            LazyVGrid(columns: Array(repeating: GridItem(.fixed(30)), count: 8), spacing: 8) {
                ForEach(Palette.collectionIcons, id: \.self) { icon in
                    Image(systemName: icon)
                        .frame(width: 28, height: 28)
                        .background(collection.icon == icon ? Color(hex: collection.colorHex).opacity(0.2) : .clear, in: RoundedRectangle(cornerRadius: 6))
                        .foregroundStyle(Color(hex: collection.colorHex))
                        .onTapGesture { collection.icon = icon }
                }
            }
            Text("颜色").font(.subheadline).foregroundStyle(.secondary)
            HStack(spacing: 8) {
                ForEach(Palette.collectionColors, id: \.self) { hex in
                    Circle().fill(Color(hex: hex)).frame(width: 20, height: 20)
                        .overlay(Circle().strokeBorder(.primary.opacity(collection.colorHex == hex ? 0.7 : 0), lineWidth: 2))
                        .onTapGesture { collection.colorHex = hex }
                }
            }
            HStack {
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("保存") { onSave(collection); dismiss() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(collection.name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 340)
    }
}

struct RenameSheet: View {
    var title: String
    @State var initial: String
    var onSave: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(.headline)
            TextField("", text: $initial).textFieldStyle(.roundedBorder)
            HStack {
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("保存") { onSave(initial); dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 300)
    }
}
