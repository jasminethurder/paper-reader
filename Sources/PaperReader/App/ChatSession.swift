import SwiftUI
import PaperCore

/// 针对单篇论文的 Codex 对话
@Observable
@MainActor
final class ChatSession {
    let paperId: String
    @ObservationIgnored weak var app: AppModel?
    var messages: [ChatMessage] = []
    var isResponding = false
    var streamingReasoning = ""
    var statusText = ""
    /// 递增以通知界面刷新（流式更新时）
    var revision = 0

    @ObservationIgnored private var threadId: String?
    @ObservationIgnored private var threadKey: String = ""
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var fullText: String?

    init(paperId: String, model: AppModel) {
        self.paperId = paperId
        self.app = model
        load()
    }

    private var url: URL? { app?.files(paperId).chat }

    func load() {
        guard let url, let data = try? Data(contentsOf: url), let h = try? JSONDecoder.iso.decode(ChatHistory.self, from: data) else { return }
        messages = h.messages
    }

    func save() {
        guard let url else { return }
        var h = ChatHistory()
        h.messages = messages
        try? JSONEncoder.pretty.encode(h).write(to: url, options: .atomic)
    }

    func clear() {
        stop()
        messages = []
        threadId = nil
        save()
        revision += 1
    }

    func stop() {
        task?.cancel()
        task = nil
    }

    func send(_ text: String, quote: String? = nil, model: String?, effort: String?, webSearch: Bool) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !isResponding, let app, let paper = app.paper(paperId) else { return }
        let history = messages
        messages.append(ChatMessage(role: .user, text: trimmed, quote: quote))
        var reply = ChatMessage(role: .assistant, text: "", model: model, effort: effort)
        let replyId = reply.id
        messages.append(reply)
        isResponding = true
        streamingReasoning = ""
        statusText = "正在思考…"
        revision += 1

        let files = app.files(paperId)
        let ctx = app.paperContext(paper)
        let key = "\(model ?? "")|\(webSearch)"
        task = Task { [weak self] in
            guard let self else { return }
            do {
                if self.fullText == nil {
                    self.fullText = await Task.detached { PaperText.fullText(files: files) }.value
                }
                if self.threadId == nil || self.threadKey != key {
                    var opts = CodexThreadOptions(model: model, baseInstructions: Prompts.chatDeveloper(ctx, fullText: self.fullText ?? "", history: history), lean: true, webSearch: webSearch)
                    opts.reasoningSummary = "auto"
                    self.threadId = try await CodexService.shared.startThread(opts)
                    self.threadKey = key
                }
                let prompt = Prompts.chatUserMessage(trimmed, quote: quote)
                let throttle = Throttle(interval: 0.06)
                let r: CodexTurnResult
                do {
                    r = try await self.runTurn(prompt, model: model, effort: effort, replyId: replyId, throttle: throttle)
                } catch CodexError.rpc(let msg) where msg.lowercased().contains("thread") {
                    // 线程失效（例如 Codex 进程重启），重建后重试一次
                    var opts = CodexThreadOptions(model: model, baseInstructions: Prompts.chatDeveloper(ctx, fullText: self.fullText ?? "", history: history), lean: true, webSearch: webSearch)
                    opts.reasoningSummary = "auto"
                    self.threadId = try await CodexService.shared.startThread(opts)
                    r = try await self.runTurn(prompt, model: model, effort: effort, replyId: replyId, throttle: throttle)
                }
                reply.text = r.text
                self.setReply(replyId, text: r.text)
            } catch is CancellationError {
                self.appendNote(replyId, "（已停止）")
            } catch CodexError.cancelled {
                self.appendNote(replyId, "（已停止）")
            } catch {
                if let i = self.messages.firstIndex(where: { $0.id == replyId }) {
                    self.messages[i].failed = true
                    if self.messages[i].text.isEmpty { self.messages[i].text = "⚠️ " + error.localizedDescription }
                }
                // 下次重新建线程
                self.threadId = nil
            }
            self.isResponding = false
            self.statusText = ""
            self.streamingReasoning = ""
            self.revision += 1
            self.save()
            await self.app?.refreshRateLimit()
        }
    }

    private func runTurn(_ prompt: String, model: String?, effort: String?, replyId: String, throttle: Throttle) async throws -> CodexTurnResult {
        guard let tid = threadId else { throw CodexError.rpc("thread missing") }
        return try await CodexService.shared.runTurn(threadId: tid, text: prompt, model: model, effort: effort, reasoningSummary: "auto", timeout: 1800) { [weak self] ev in
            switch ev {
            case .text(let t):
                if throttle.ready() { Task { @MainActor in self?.setReply(replyId, text: t) } }
            case .reasoning(let r):
                Task { @MainActor in self?.streamingReasoning = r }
            case .status(let s):
                Task { @MainActor in self?.statusText = s }
            }
        }
    }

    private func setReply(_ id: String, text: String) {
        guard let i = messages.firstIndex(where: { $0.id == id }) else { return }
        if messages[i].text != text {
            messages[i].text = text
            if !text.isEmpty { statusText = "" }
            revision += 1
        }
    }

    private func appendNote(_ id: String, _ note: String) {
        guard let i = messages.firstIndex(where: { $0.id == id }) else { return }
        messages[i].text += messages[i].text.isEmpty ? note : "\n\n" + note
    }

    func delete(_ id: String) {
        messages.removeAll { $0.id == id }
        revision += 1
        save()
    }
}

/// 一个 PDF 的标注集合（存为 JSON 旁注文件）
@Observable
@MainActor
final class AnnotationStore {
    let url: URL
    var items: [PaperAnnotation] = []
    var revision = 0
    /// 所有标注文件共用一个串行写队列，保证写入顺序
    private static let writeQueue = DispatchQueue(label: "annotations.write", qos: .utility)

    init(url: URL) {
        self.url = url
        guard let data = try? Data(contentsOf: url) else { return }
        if let list = PaperAnnotation.decodeList(data) {
            items = list
        } else {
            // 文件无法解析：改名保留，避免下次保存时用空列表覆盖掉用户的标注
            LibraryStore.quarantine(url)
        }
    }

    func add(_ a: PaperAnnotation) {
        items.append(a)
        changed()
    }

    func update(_ a: PaperAnnotation) {
        if let i = items.firstIndex(where: { $0.id == a.id }) { items[i] = a; changed() }
    }

    func remove(_ id: String) {
        items.removeAll { $0.id == id }
        changed()
    }

    private func changed() {
        revision += 1
        guard let data = try? JSONEncoder.pretty.encode(items) else { return }
        let url = self.url
        Self.writeQueue.async {
            do { try data.write(to: url, options: .atomic) } catch {
                Task { @MainActor in
                    NotificationCenter.default.post(name: .libraryWriteFailed, object: "保存标注失败：\(error.localizedDescription)")
                }
            }
        }
    }

    var sorted: [PaperAnnotation] {
        items.sorted { ($0.page, -($0.rects.first?.y ?? 0)) < ($1.page, -($1.rects.first?.y ?? 0)) }
    }
}
