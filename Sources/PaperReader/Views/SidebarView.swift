import SwiftUI
import PaperCore

struct SidebarView: View {
    @Environment(AppModel.self) private var model
    @State private var editing: PaperCollection?
    @State private var creating = false
    @State private var renamingTag: String?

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
            if !model.activeJobs.isEmpty {
                Button { showJobs.toggle() } label: {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.mini)
                        Text("\(model.activeJobs.count) 个任务进行中").font(.system(size: 11.5))
                        Spacer()
                        Image(systemName: "chevron.up").font(.system(size: 9))
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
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

struct JobsPopover: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("进行中的任务").font(.headline)
            ForEach(model.activeJobs) { j in
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Image(systemName: j.kind.symbol).foregroundStyle(Palette.accent)
                        Text(model.paper(j.paperId)?.displayTitle ?? j.paperId).lineLimit(1).font(.system(size: 12, weight: .medium))
                        Spacer()
                        Button { model.cancelJob(j.paperId, j.kind) } label: { Image(systemName: "xmark.circle.fill") }
                            .buttonStyle(.borderless).foregroundStyle(.secondary)
                    }
                    if j.progress >= 0 { ProgressView(value: j.progress) } else { ProgressView().progressViewStyle(.linear) }
                    Text([j.stage, j.detail].compactMap { $0 }.joined(separator: " · ")).font(.system(size: 11)).foregroundStyle(.secondary)
                }
            }
        }
        .padding(14)
        .frame(width: 340)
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
