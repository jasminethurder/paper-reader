import SwiftUI
import PaperCore

enum BilingualLayout: String, CaseIterable, Identifiable {
    case side, interleave, zh, en
    var id: String { rawValue }
    var label: String {
        switch self {
        case .side: return "左右对照"
        case .interleave: return "上下对照"
        case .zh: return "仅中文"
        case .en: return "仅英文"
        }
    }
}

/// 跳转到双语视图中的某个高亮
struct BilingualJump: Equatable {
    var key: String
    var hid: String?
    var nonce = UUID()
}

/// 逐段双语对照（网页渲染，支持公式、图片、交叉引用、高亮）
struct BilingualView: View {
    @Environment(AppModel.self) private var model
    let paperId: String
    let token: String
    var jump: BilingualJump?
    var onAsk: (String) -> Void
    var onTranslate: (String) -> Void
    @State private var web = LazyWeb(page: "bilingual.html")
    @AppStorage("bilingual.layout") private var layout: BilingualLayout = .side
    @State private var loadedToken = ""
    @State private var rendered = false
    @State private var pendingJump: BilingualJump?

    var store: AnnotationStore { model.annotationStore(for: paperId, doc: "bilingual") }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Picker("", selection: $layout) {
                    ForEach(BilingualLayout.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 300)
                Text("选中文字可高亮（中英文均可），点击高亮可改色或删除")
                    .font(.system(size: 11)).foregroundStyle(.tertiary).lineLimit(1)
                Spacer()
                Button { setFont(-1) } label: { Image(systemName: "textformat.size.smaller") }.help("缩小字号")
                Text("\(Int(model.settings.bilingualFontSize))").font(.system(size: 11).monospacedDigit()).foregroundStyle(.secondary)
                Button { setFont(1) } label: { Image(systemName: "textformat.size.larger") }.help("放大字号")
            }
            .buttonStyle(.borderless)
            .controlSize(.small)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(.bar)
            Divider()
            WebHost(controller: web.controller)
        }
        .onAppear { setup(); load() }
        .onChange(of: token) { load() }
        .onChange(of: layout) { web.controller.invoke("setOptions", ["layout": layout.rawValue]) }
        .onChange(of: store.revision) { pushHighlights() }
        .onChange(of: jump) { if let jump { perform(jump) } }
    }

    func setup() {
        let pid = paperId
        web.controller.onMessage = { msg in
            let store = model.annotationStore(for: pid, doc: "bilingual")
            switch msg["action"] as? String {
            case "rendered":
                rendered = true
                pushHighlights()
                if let j = pendingJump ?? jump { perform(j) }
            case "copy":
                if let t = msg["text"] as? String { copyToPasteboard(t); model.toast("已复制") }
            case "ask":
                if let t = msg["text"] as? String { onAsk(t) }
            case "translate":
                if let t = msg["text"] as? String { onTranslate(t) }
            case "highlight":
                guard let h = msg["h"] as? [String: Any], let id = h["id"] as? String else { return }
                store.add(PaperAnnotation(id: id, kind: .highlight, page: h["idx"] as? Int ?? 0, rects: [],
                                          colorHex: h["color"] as? String ?? HighlightColor.yellow.hex,
                                          text: h["text"] as? String ?? "", note: "",
                                          anchor: h["key"] as? String, lang: h["lang"] as? String,
                                          start: h["start"] as? Int, end: h["end"] as? Int))
            case "unhighlight":
                if let id = msg["id"] as? String { store.remove(id) }
            case "recolor":
                if let id = msg["id"] as? String, let c = msg["color"] as? String, var a = store.items.first(where: { $0.id == id }) {
                    a.colorHex = c
                    store.update(a)
                }
            case "note":
                if let id = msg["id"] as? String, var a = store.items.first(where: { $0.id == id }),
                   let note = promptNote(a.note, context: a.text) {
                    a.note = note
                    store.update(a)
                }
            default: break
            }
        }
        web.controller.webView.extraMenuItems = { text in
            [ClosureMenuItem(title: "翻译", symbol: "character.bubble") { onTranslate(text) },
             ClosureMenuItem(title: "问 Codex…", symbol: "bubble.left.and.text.bubble.right") { onAsk(text) },
             ClosureMenuItem(title: "复制", symbol: "doc.on.doc") { copyToPasteboard(text) }]
        }
    }

    func load() {
        guard loadedToken != token else { return }
        loadedToken = token
        rendered = false
        let url = model.files(paperId).bilingual
        let layoutValue = layout.rawValue
        let size = Int(model.settings.bilingualFontSize)
        Task.detached(priority: .userInitiated) {
            guard let data = try? Data(contentsOf: url) else { return }
            let json = String(decoding: data, as: UTF8.self)
            await MainActor.run {
                web.controller.invokeRaw("render", json: json, "{\"layout\":\"\(layoutValue)\",\"fontSize\":\(size)}")
            }
        }
    }

    func pushHighlights() {
        guard rendered else { return }
        let list: [[String: Any]] = store.items.compactMap { a in
            guard let key = a.anchor, let lang = a.lang, let s = a.start, let e = a.end else { return nil }
            return ["id": a.id, "key": key, "lang": lang, "start": s, "end": e, "color": a.colorHex, "note": a.note, "text": a.text]
        }
        web.controller.invoke("setHighlights", list)
    }

    func perform(_ j: BilingualJump) {
        guard rendered else { pendingJump = j; return }
        pendingJump = nil
        if let hid = j.hid { web.controller.invoke("scrollToKey", j.key, hid) } else { web.controller.invoke("scrollToKey", j.key) }
    }

    func setFont(_ delta: Double) {
        model.settings.bilingualFontSize = min(26, max(12, model.settings.bilingualFontSize + delta))
        web.controller.invoke("setOptions", ["fontSize": Int(model.settings.bilingualFontSize)])
    }
}
