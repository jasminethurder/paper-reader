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
        .commands { AppCommands(model: model) }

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
                else if ArxivID.parse(u.absoluteString) != nil { model?.addArxiv(u.absoluteString) }
            }
        }
    }
}

struct AppCommands: Commands {
    let model: AppModel

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("添加论文…") {
                model.addSheetPrefill = ""
                model.showAddSheet = true
            }
            .keyboardShortcut("n", modifiers: .command)
            Button("从剪贴板添加 arXiv 论文") {
                if let s = NSPasteboard.general.string(forType: .string) { model.addArxiv(s) }
            }
            .keyboardShortcut("v", modifiers: [.command, .shift])
            Button("导入本地文件…") { importPDFPanel(model) }
                .keyboardShortcut("o", modifiers: .command)
        }
        CommandMenu("论文") {
            if let paper = model.selectedPaper {
                Button("附加补充材料…") { attachSupplementPanel(model, paperId: paper.id) }
                    .disabled(!FileManager.default.fileExists(atPath: model.files(paper.id).originalPDF.path))
                Divider()
            }
            Button("翻译为中文") { if let p = model.selectedPaper { model.translate(p.id) } }
                .keyboardShortcut("t", modifiers: [.command, .shift])
                .disabled(model.selectedPaper == nil)
            Button("AI 精读总结") { if let p = model.selectedPaper { model.summarize(p.id) } }
                .keyboardShortcut("s", modifiers: [.command, .shift])
                .disabled(model.selectedPaper == nil)
            Divider()
            Button("收藏 / 取消收藏") { if let p = model.selectedPaper { model.update(p.id) { $0.starred.toggle() } } }
                .keyboardShortcut("d", modifiers: .command)
                .disabled(model.selectedPaper == nil)
            Button("在 Finder 中显示") { if let p = model.selectedPaper { model.revealInFinder(p.id) } }
                .keyboardShortcut("r", modifiers: [.command, .shift])
                .disabled(model.selectedPaper == nil)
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
