import SwiftUI
import AppKit
import PaperCore

@main
struct PaperReaderApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var model = AppModel()

    var body: some Scene {
        Window("Paper Reader", id: "main") {
            ContentView()
                .environment(model)
                .frame(minWidth: 980, minHeight: 620)
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                    model.checkClipboard()
                }
                .onAppear { appDelegate.model = model }
        }
        .windowToolbarStyle(.unified(showsTitle: false))
        .defaultSize(width: 1440, height: 900)
        .commands {
            AppCommands(model: model)
            ReaderCommands()
        }

        // 在新窗口中阅读（两篇对照着看）
        WindowGroup("论文", id: "paper", for: String.self) { $paperId in
            if let paperId {
                PaperWindow(paperId: paperId)
                    .environment(model)
                    .frame(minWidth: 760, minHeight: 520)
                    // 重新打开 app 时可能只恢复了论文窗口，主窗口不出现；这里也把 model 交给 AppDelegate，退出时才能保存
                    .onAppear { appDelegate.model = model }
            }
        }
        .windowToolbarStyle(.unified(showsTitle: true))
        .defaultSize(width: 1180, height: 860)

        Settings {
            SettingsView()
                .environment(model)
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    weak var model: AppModel?

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationWillTerminate(_ notification: Notification) {
        MainActor.assumeIsolated {
            // 让打开着的阅读区先保存阅读位置
            NotificationCenter.default.post(name: .saveReaderState, object: nil)
            model?.commitAllOpened()
            // 等待排队中的写入完成，避免退出时丢失最后的修改
            model?.store.flush()
        }
        CodexAppServer.terminateAll()
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        Task { @MainActor in
            for u in urls {
                if u.isFileURL { model?.importFiles([u]) }
                else if AppModel.canAddLink(u.absoluteString) { model?.addLink(u.absoluteString) }
            }
        }
    }
}

struct AppCommands: Commands {
    let model: AppModel
    @Environment(\.openWindow) private var openWindow
    /// 当前窗口正在阅读的论文（独立论文窗口里是那篇，主窗口里是列表选中的那篇）
    @FocusedValue(\.readerActions) private var reader

    var target: Paper? { reader.flatMap { model.paper($0.paperId) } ?? model.selectedPaper }

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("添加论文…") {
                model.addSheetPrefill = ""
                model.showAddSheet = true
            }
            .keyboardShortcut("n", modifiers: .command)
            Button("从剪贴板添加链接") {
                if let s = NSPasteboard.general.string(forType: .string), AppModel.canAddLink(s) { model.addLink(s) }
                else { model.toast("剪贴板里没有可添加的链接", error: true) }
            }
            .keyboardShortcut("v", modifiers: [.command, .shift])
            Button("导入本地文件…") { importPDFPanel(model) }
                .keyboardShortcut("o", modifiers: .command)
        }
        CommandMenu("论文") {
            Button("在新窗口中打开") { if let p = model.selectedPaper { openWindow(id: "paper", value: p.id) } }
                .keyboardShortcut("o", modifiers: [.command, .option])
                .disabled(model.selectedPaper == nil)
            Divider()
            if let paper = target {
                Button("附加补充材料…") { attachSupplementPanel(model, paperId: paper.id) }
                    .disabled(!FileManager.default.fileExists(atPath: model.files(paper.id).originalPDF.path))
                Divider()
            }
            Button("翻译为中文") { if let p = target { model.translate(p.id) } }
                .keyboardShortcut("t", modifiers: [.command, .shift])
                .disabled(target == nil)
            Button("AI 精读总结") { if let p = target { model.summarize(p.id) } }
                .keyboardShortcut("s", modifiers: [.command, .shift])
                .disabled(target == nil)
            Divider()
            Button("收藏 / 取消收藏") { if let p = target { model.update(p.id) { $0.starred.toggle() } } }
                .keyboardShortcut("d", modifiers: .command)
                .disabled(target == nil)
            Button("在 Finder 中显示") { if let p = target { model.revealInFinder(p.id) } }
                .keyboardShortcut("r", modifiers: [.command, .shift])
                .disabled(target == nil)
        }
    }
}

@MainActor
func attachSupplementPanel(_ model: AppModel, paperId: String) {
    let panel = NSOpenPanel()
    panel.allowedContentTypes = [.pdf]
    panel.message = "选择要附加到这篇论文末尾的补充材料 PDF。"
    panel.prompt = "附加"
    if panel.runModal() == .OK, let url = panel.url {
        model.addSupplement(url, to: paperId)
    }
}

@MainActor
func importPDFPanel(_ model: AppModel) {
    let panel = NSOpenPanel()
    panel.allowedContentTypes = [.pdf, .zip, .gzip, .folder, .init(filenameExtension: "tex") ?? .plainText,
                                 .init(filenameExtension: "tgz") ?? .gzip, .init(filenameExtension: "tar") ?? .data]
    panel.canChooseDirectories = true
    panel.allowsMultipleSelection = true
    panel.message = "选择 PDF，或 LaTeX 工程（文件夹 / .zip / .tar.gz / .tex）。LaTeX 工程可以翻译成保留版式的中文 PDF。"
    panel.prompt = "导入"
    if panel.runModal() == .OK {
        model.importFiles(panel.urls)
    }
}

/// 独立的论文窗口
struct PaperWindow: View {
    @Environment(AppModel.self) private var model
    let paperId: String

    var body: some View {
        if model.paper(paperId) != nil {
            PaperDetailView(paperId: paperId, columns: .constant(.detailOnly), standalone: true)
                .overlay(alignment: .bottom) { ToastStack().padding(.bottom, 18) }
        } else {
            ContentUnavailableView(model.libraryLoaded ? "这篇论文已不在文献库中" : "正在加载…", systemImage: "doc.questionmark")
        }
    }
}
