import SwiftUI
import PaperCore

struct InspectorView: View {
    @Environment(AppModel.self) private var model
    let paperId: String
    @Binding var tab: InspectorTab
    @Binding var chatQuote: String?
    var onJump: (String, PaperAnnotation) -> Void
    /// 跳到某个 PDF 的某一页（页码从 0 开始）
    var onJumpToPage: (String, Int) -> Void = { _, _ in }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 2) {
                ForEach(InspectorTab.allCases) { t in
                    Button {
                        withAnimation(.snappy(duration: 0.2)) { tab = t }
                    } label: {
                        VStack(spacing: 3) {
                            Image(systemName: t.symbol).font(.system(size: 13, weight: .medium))
                            Text(t.label).font(.system(size: 10.5, weight: tab == t ? .semibold : .regular))
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                        .foregroundStyle(tab == t ? Palette.accent : .secondary)
                        .background(tab == t ? Palette.accent.opacity(0.1) : .clear, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .overlay(alignment: .topTrailing) { badge(for: t) }
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            Divider()
            Group {
                switch tab {
                case .summary: SummaryView(paperId: paperId)
                case .chat: ChatView(paperId: paperId, quote: $chatQuote)
                case .notes: NotesView(paperId: paperId, onJumpToPage: onJumpToPage)
                case .annotations: AnnotationsView(paperId: paperId, onJump: onJump)
                case .info: InfoView(paperId: paperId)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    @ViewBuilder
    func badge(for t: InspectorTab) -> some View {
        if t == .summary && (model.isRunning(paperId, .summary) || model.isRunning(paperId, .brief)) {
            Circle().fill(Palette.accent).frame(width: 6, height: 6).padding(6)
        }
    }
}

// MARK: - 笔记

struct NotesView: View {
    @Environment(AppModel.self) private var model
    let paperId: String
    var onJumpToPage: (String, Int) -> Void = { _, _ in }
    @State private var text = ""
    @AppStorage("notes.layout") private var layout = "edit"   // edit / split / preview
    @State private var saveTask: Task<Void, Never>?
    @State private var loaded = false

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Picker("", selection: $layout) {
                    Text("编辑").tag("edit")
                    Text("分屏").tag("split")
                    Text("预览").tag("preview")
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 180)
                Spacer()
                Menu {
                    Button("复制全部") { copyToPasteboard(text) }
                    Button("导出 Markdown…") { export() }
                } label: { Image(systemName: "ellipsis.circle") }
                .menuStyle(.borderlessButton)
                .fixedSize()
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            Divider()
            switch layout {
            case "preview":
                previewPane
            case "split":
                // 面板宽时左右分屏，窄时上下分屏
                GeometryReader { geo in
                    if geo.size.width >= 620 {
                        HSplitView { editor.frame(minWidth: 220); previewPane.frame(minWidth: 220) }
                    } else {
                        VSplitView { editor.frame(minHeight: 120); previewPane.frame(minHeight: 120) }
                    }
                }
            default:
                editor
            }
        }
        .onAppear { load() }
        .onDisappear { saveNow() }
        .onReceive(NotificationCenter.default.publisher(for: .notesChanged)) { n in
            if (n.object as? String) == paperId { loaded = false; load() }
        }
    }

    var editor: some View {
        TextEditor(text: $text)
            .font(.system(size: 13))
            .scrollContentBackground(.hidden)
            .padding(8)
            .overlay(alignment: .topLeading) {
                if text.isEmpty {
                    Text("在这里记录你的想法…\n支持 Markdown 和 $公式$。\n在 PDF 中右键选中文字 →「加入笔记」可快速摘录。")
                        .font(.system(size: 12.5)).foregroundStyle(.tertiary).padding(14).allowsHitTesting(false)
                }
            }
            .onChange(of: text) { scheduleSave() }
    }

    /// 预览中的“第 N 页”可以点击跳回 PDF
    var previewPane: some View {
        MarkdownWebView(markdown: text.isEmpty ? "*还没有笔记*" : NoteLinks.linkify(text)) { msg in
            guard msg["action"] as? String == "page", let href = msg["href"] as? String, let link = NoteLinks.parse(href) else { return }
            onJumpToPage(link.doc, link.page - 1)
        }
    }

    func load() {
        guard !loaded else { return }
        text = TextFile.read(model.files(paperId).notes) ?? ""
        loaded = true
    }

    func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task {
            try? await Task.sleep(nanoseconds: 700_000_000)
            if !Task.isCancelled { saveNow() }
        }
    }

    func saveNow() {
        guard loaded else { return }
        let url = model.files(paperId).notes
        let existing = TextFile.read(url) ?? ""
        if existing != text { try? TextFile.write(text, to: url) }
    }

    func export() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.init(filenameExtension: "md")!]
        panel.nameFieldStringValue = (model.paper(paperId)?.displayTitle.prefix(60).description ?? "notes") + " 笔记.md"
        if panel.runModal() == .OK, let u = panel.url { try? TextFile.write(text, to: u) }
    }
}

// MARK: - 标注列表

struct AnnotationsView: View {
    @Environment(AppModel.self) private var model
    let paperId: String
    var onJump: (String, PaperAnnotation) -> Void
    @AppStorage("annotations.doc") private var doc = "original"

    static let docs: [(String, String)] = [("original", "原文 PDF"), ("translated", "中文 PDF"), ("bilingual", "双语")]

    var body: some View {
        let store = model.annotationStore(for: paperId, doc: doc)
        VStack(spacing: 0) {
            Picker("", selection: $doc) {
                ForEach(Self.docs, id: \.0) { d in
                    let n = model.annotationStore(for: paperId, doc: d.0).items.count
                    Text(n > 0 ? "\(d.1) \(n)" : d.1).tag(d.0)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(10)
            Divider()
            if store.items.isEmpty {
                ContentUnavailableView("还没有标注", systemImage: "highlighter",
                                       description: Text(doc == "bilingual" ? "在双语视图中选中文字（中文或英文），点浮动工具条上的颜色即可高亮" : "在 PDF 中选中文字，点工具栏的高亮按钮（⌘⇧H）或右键选择颜色"))
            } else {
                List {
                    ForEach(store.sorted) { a in
                        AnnotationRow(annotation: a, store: store)
                            .contentShape(Rectangle())
                            .onTapGesture { onJump(doc, a) }
                    }
                }
                .listStyle(.inset)
                HStack {
                    Text("\(store.items.count) 条标注 · 点击跳转").font(.system(size: 11)).foregroundStyle(.secondary)
                    Spacer()
                    Button("导出到笔记") { exportToNotes(store) }.controlSize(.small)
                }
                .padding(10)
            }
        }
    }

    func exportToNotes(_ store: AnnotationStore) {
        let url = model.files(paperId).notes
        var notes = TextFile.read(url) ?? ""
        let name = Self.docs.first { $0.0 == doc }?.1 ?? doc
        notes += (notes.isEmpty ? "" : "\n\n") + "## 标注摘录（\(name)）\n\n"
        for a in store.sorted {
            notes += "> " + a.text.replacingOccurrences(of: "\n", with: " ") + (doc == "bilingual" ? "\n" : "（\(NoteLinks.pageLabel(page: a.page + 1, doc: doc))）\n")
            if !a.note.isEmpty { notes += "\n" + a.note + "\n" }
            notes += "\n"
        }
        try? TextFile.write(notes, to: url)
        NotificationCenter.default.post(name: .notesChanged, object: paperId)
        model.toast("已导出到笔记")
    }
}

struct AnnotationRow: View {
    let annotation: PaperAnnotation
    let store: AnnotationStore
    @State private var editing = false
    @State private var note = ""
    @State private var hovering = false

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            RoundedRectangle(cornerRadius: 2).fill(Color(hex: annotation.colorHex)).frame(width: 4)
            VStack(alignment: .leading, spacing: 4) {
                Text(annotation.text).font(.system(size: 12)).lineLimit(4)
                if editing {
                    TextField("批注", text: $note, axis: .vertical)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 12))
                        .onSubmit { save() }
                    HStack {
                        Button("保存") { save() }
                        Button("取消") { editing = false }
                    }
                    .controlSize(.mini)
                } else if !annotation.note.isEmpty {
                    Text(annotation.note).font(.system(size: 11.5)).foregroundStyle(Palette.accent)
                }
                HStack(spacing: 6) {
                    if let lang = annotation.lang {
                        Text(lang == "zh" ? "中文" : "英文").font(.system(size: 10.5)).foregroundStyle(.tertiary)
                    } else {
                        Text("第 \(annotation.page + 1) 页").font(.system(size: 10.5)).foregroundStyle(.tertiary)
                    }
                    Spacer()
                    if hovering && !editing {
                        ForEach(HighlightColor.all, id: \.hex) { c in
                            Circle().fill(Color(hex: c.hex)).frame(width: 10, height: 10)
                                .onTapGesture { var a = annotation; a.colorHex = c.hex; store.update(a) }
                        }
                        Button { note = annotation.note; editing = true } label: { Image(systemName: "square.and.pencil") }
                            .buttonStyle(.borderless).help("批注")
                        Button { withAnimation { store.remove(annotation.id) } } label: { Image(systemName: "trash") }
                            .buttonStyle(.borderless).foregroundStyle(.red).help("删除标注")
                    }
                }
                .font(.system(size: 11))
            }
        }
        .padding(.vertical, 3)
        .onHover { hovering = $0 }
        .contextMenu {
            Button("编辑批注") { note = annotation.note; editing = true }
            Button("复制文字") { copyToPasteboard(annotation.text) }
            Divider()
            Button("删除标注", role: .destructive) { store.remove(annotation.id) }
        }
    }

    func save() {
        var a = annotation
        a.note = note
        store.update(a)
        editing = false
    }
}
