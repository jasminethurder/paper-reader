import SwiftUI
import PaperCore

/// 针对当前论文的 Codex 对话
struct ChatView: View {
    @Environment(AppModel.self) private var model
    let paperId: String
    @Binding var quote: String?
    @State private var input = ""
    @State private var web = LazyWeb(page: "chat.html")
    /// 上次完整推送给网页的消息数；流式输出时只推送最后一条
    @State private var pushedCount = -1
    @FocusState private var focused: Bool

    var session: ChatSession { model.chatSession(for: paperId) }

    var body: some View {
        @Bindable var model = model
        let s = session
        VStack(spacing: 0) {
            header
            Divider()
            ZStack {
                WebHost(controller: web.controller)
                    .opacity(s.messages.isEmpty ? 0 : 1)
                if s.messages.isEmpty { emptyState }
            }
            Divider()
            composer(s)
        }
        .onAppear {
            setupBridge()
            push(scroll: true)
            focused = true
        }
        .onChange(of: s.revision) { pushIncremental() }
        .onChange(of: s.streamingReasoning) { pushIncremental() }
        .onChange(of: s.statusText) { pushIncremental() }
        .onChange(of: quote) { if quote != nil { focused = true } }
    }

    // MARK: 顶部：模型与思考强度

    var currentModel: CodexModel? {
        let id = model.settings.chatModel
        return model.models.first { $0.id == id } ?? model.models.first(where: \.isDefault) ?? model.models.first
    }

    var efforts: [String] {
        let e = currentModel?.efforts ?? []
        return e.isEmpty ? ["low", "medium", "high"] : e
    }

    var header: some View {
        @Bindable var model = model
        return HStack(spacing: 8) {
            Menu {
                if model.models.isEmpty {
                    Text(model.codexState.isReady ? "没有可用模型" : "Codex 未连接")
                }
                ForEach(model.models) { m in
                    Button {
                        model.settings.chatModel = m.id
                        if !m.efforts.contains(model.settings.chatEffort) { model.settings.chatEffort = m.defaultEffort }
                    } label: {
                        if m.id == currentModel?.id { Label(m.displayName, systemImage: "checkmark") } else { Text(m.displayName) }
                    }
                    .help(m.description)
                }
                Divider()
                Button("刷新模型列表") { Task { await model.refreshCodex() } }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "cpu")
                    Text(currentModel?.displayName ?? "选择模型").lineLimit(1)
                }
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .help(currentModel?.description ?? "选择 Codex 模型")

            Menu {
                ForEach(efforts, id: \.self) { e in
                    Button {
                        model.settings.chatEffort = e
                    } label: {
                        if e == model.settings.chatEffort { Label(EffortLabel.label(e), systemImage: "checkmark") } else { Text(EffortLabel.label(e)) }
                    }
                }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "brain")
                    Text("思考：" + EffortLabel.label(effectiveEffort))
                }
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .help("思考强度：越高越深入，但更慢、更耗额度")

            Spacer()
            Toggle(isOn: $model.settings.chatWebSearch) {
                Image(systemName: "globe")
            }
            .toggleStyle(.button)
            .help("允许 Codex 联网搜索（用于对比最新工作等）")
            Button {
                session.clear()
            } label: { Image(systemName: "trash") }
            .buttonStyle(.borderless)
            .help("清空对话")
            .disabled(session.messages.isEmpty)
        }
        .font(.system(size: 11.5))
        .controlSize(.small)
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
    }

    var effectiveEffort: String {
        efforts.contains(model.settings.chatEffort) ? model.settings.chatEffort : (currentModel?.defaultEffort ?? efforts.first ?? "medium")
    }

    // MARK: 空状态

    var emptyState: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("和这篇论文对话").font(.system(size: 15, weight: .semibold))
                    Text("Codex 已读入论文全文。可以直接提问，或在 PDF 中选中文字后右键「问 Codex」。")
                        .font(.system(size: 12)).foregroundStyle(.secondary)
                }
                Text("试试这些问题").font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary).padding(.top, 6)
                ForEach(Prompts.quickQuestions, id: \.0) { q in
                    Button {
                        send(q.1)
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(q.0).font(.system(size: 12, weight: .semibold)).foregroundStyle(Palette.accent)
                            Text(q.1).font(.system(size: 11.5)).foregroundStyle(.secondary).lineLimit(2).multilineTextAlignment(.leading)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(10)
                        .background(Palette.accent.opacity(0.06), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .disabled(!model.codexState.isReady)
                }
            }
            .padding(14)
        }
    }

    // MARK: 输入区

    func composer(_ s: ChatSession) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if let q = quote {
                HStack(alignment: .top, spacing: 6) {
                    RoundedRectangle(cornerRadius: 1.5).fill(Color(hex: "#8E6CF0")).frame(width: 3)
                    Text(q).font(.system(size: 11.5)).foregroundStyle(.secondary).lineLimit(3)
                    Spacer()
                    Button { quote = nil } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.tertiary) }
                        .buttonStyle(.borderless)
                }
                .padding(8)
                .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 8))
            }
            HStack(alignment: .bottom, spacing: 8) {
                TextField(quote != nil ? "关于这段内容，你想问什么？" : "向 Codex 提问…（⏎ 发送，⌥⏎ 换行）", text: $input, axis: .vertical)
                    .textFieldStyle(.plain)
                    .font(.system(size: 13))
                    .lineLimit(1...8)
                    .focused($focused)
                    .onSubmit { send(input) }
                    .disabled(!model.codexState.isReady)
                if s.isResponding {
                    Button { s.stop() } label: {
                        Image(systemName: "stop.circle.fill").font(.system(size: 22)).foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .help("停止生成")
                } else {
                    Button { send(input) } label: {
                        Image(systemName: "arrow.up.circle.fill").font(.system(size: 22))
                            .foregroundStyle(input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? Color.secondary.opacity(0.4) : Palette.accent)
                    }
                    .buttonStyle(.plain)
                    .disabled(input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .keyboardShortcut(.return, modifiers: .command)
                }
            }
            .padding(10)
            .background(.background, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(focused ? Palette.accent.opacity(0.6) : Color.secondary.opacity(0.25), lineWidth: 1))
            if !model.codexState.isReady {
                Text("Codex 未连接，请在设置中检查").font(.system(size: 11)).foregroundStyle(.orange)
            }
        }
        .padding(10)
    }

    func send(_ text: String) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, model.codexState.isReady else { return }
        session.send(t, quote: quote, model: currentModel?.id, effort: effectiveEffort, webSearch: model.settings.chatWebSearch)
        input = ""
        quote = nil
        push(scroll: true)
    }

    // MARK: 网页渲染

    func setupBridge() {
        let pid = paperId
        web.controller.onMessage = { msg in
            let s = model.chatSession(for: pid)
            guard let id = msg["id"] as? String, let m = s.messages.first(where: { $0.id == id }) else { return }
            switch msg["action"] as? String {
            case "copy": copyToPasteboard(m.text); model.toast("已复制")
            case "note":
                let url = model.files(pid).notes
                var notes = TextFile.read(url) ?? ""
                notes += (notes.isEmpty ? "" : "\n\n") + m.text + "\n"
                try? TextFile.write(notes, to: url)
                NotificationCenter.default.post(name: .notesChanged, object: pid)
                model.toast("已加入笔记")
            case "delete": s.delete(id)
            default: break
            }
        }
        web.controller.webView.extraMenuItems = { text in
            [ClosureMenuItem(title: "引用并追问", symbol: "quote.bubble") { quote = text }]
        }
    }

    func messageDict(_ m: ChatMessage) -> [String: Any] {
        var d: [String: Any] = ["id": m.id, "role": m.role.rawValue, "text": m.text, "failed": m.failed]
        if let q = m.quote { d["quote"] = q }
        if let mid = m.model { d["model"] = model.models.first { $0.id == mid }?.displayName ?? mid }
        if let e = m.effort { d["effortLabel"] = "思考" + EffortLabel.label(e) }
        return d
    }

    func push(scroll: Bool) {
        let s = session
        pushedCount = s.messages.count
        let state: [String: Any] = ["messages": s.messages.map(messageDict), "responding": s.isResponding, "status": s.statusText,
                                    "reasoning": s.streamingReasoning, "scrollToBottom": scroll]
        web.controller.invoke("render", state)
    }

    /// 流式输出时只把正在生成的最后一条消息发给网页（以前每次都序列化整段对话）
    func pushIncremental() {
        let s = session
        guard s.isResponding, s.messages.count == pushedCount, let last = s.messages.last else {
            push(scroll: false)
            return
        }
        let status: [String: Any] = ["responding": true, "status": s.statusText, "reasoning": s.streamingReasoning]
        web.controller.invoke("updateLast", messageDict(last), status)
    }
}
