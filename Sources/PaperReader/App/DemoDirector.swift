#if DEMO
import AppKit
import PaperCore
import SwiftUI

// 录制 README 演示动图用的自动演示脚本。只在带 DEMO 编译开关时编进去（scripts/demo/make_demo.sh），
// 平常打包的 App 里没有这段代码。
//
// 约定：
// - 环境变量 PR_DEMO=<场景>（seed / import / translate / compare / radar），PR_DEMO_DIR=<输出目录>；
// - 启动后把窗口固定为 1440×900 点，写 $PR_DEMO_DIR/ready；等 $PR_DEMO_DIR/go 出现后开始，结束时写 done；
// - 每一步写一行到 $PR_DEMO_DIR/events.jsonl：{"t": 墙上时间, "e": 事件名}。
//   scripts/demo/scenes/*.json 按这些事件名剪辑、放光标；改了这里的步骤或界面布局，要同步调整那里的时间和坐标。

@Observable @MainActor
final class DemoHooks {
    static let shared = DemoHooks()
    var importText: String?
    var submitImport = 0
    var readingMode: ReadingMode?
    var modeTick = 0
    @ObservationIgnored weak var originalCtl: PDFController?
    @ObservationIgnored weak var translatedCtl: PDFController?
}

@MainActor
enum DemoDirector {
    static let env = ProcessInfo.processInfo.environment
    static var dir: URL { URL(fileURLWithPath: env["PR_DEMO_DIR"] ?? NSTemporaryDirectory()) }

    static var started = false
    static func start(_ app: AppModel) {
        guard !started, let scene = env["PR_DEMO"] else { return }
        started = true
        Task { @MainActor in
            // 固定窗口大小（录制前），然后通知调度脚本可以开始录制
            await sleep(0.8)
            if let w = NSApp.windows.first(where: { $0.isVisible && $0.frame.width > 400 }) {
                if w.styleMask.contains(.fullScreen) { w.toggleFullScreen(nil); await sleep(1.5) }
                let vf = (w.screen ?? NSScreen.main!).visibleFrame
                let size = NSSize(width: 1440, height: 900)
                w.setFrame(NSRect(x: vf.midX - size.width / 2, y: vf.midY - size.height / 2, width: size.width, height: size.height), display: true)
            }
            await sleep(0.5)
            try? Data().write(to: dir.appendingPathComponent("ready"))
            // 等录制开始
            while !FileManager.default.fileExists(atPath: dir.appendingPathComponent("go").path) {
                try? await Task.sleep(nanoseconds: 100_000_000)
            }
            mark("start")
            switch scene {
            case "seed": await seed(app)
            case "import": await importScene(app)
            case "translate": await translateScene(app)
            case "compare": await compareScene(app)
            case "radar": await radarScene(app)
            default: mark("unknown-scene")
            }
            mark("end")
            try? Data().write(to: dir.appendingPathComponent("done"))
        }
    }

    static func mark(_ e: String) {
        let line = "{\"t\": \(Date().timeIntervalSince1970), \"e\": \"\(e)\"}\n"
        let url = dir.appendingPathComponent("events.jsonl")
        if let h = try? FileHandle(forWritingTo: url) {
            h.seekToEndOfFile(); h.write(line.data(using: .utf8)!); try? h.close()
        } else {
            try? line.data(using: .utf8)!.write(to: url)
        }
    }

    static func sleep(_ s: Double) async { try? await Task.sleep(nanoseconds: UInt64(s * 1_000_000_000)) }

    @discardableResult
    static func wait(timeout: Double, every: Double = 0.25, _ cond: () -> Bool) async -> Bool {
        let end = Date().addingTimeInterval(timeout)
        while Date() < end {
            if cond() { return true }
            await sleep(every)
        }
        return cond()
    }

    static func setMode(_ m: ReadingMode) {
        DemoHooks.shared.readingMode = m
        DemoHooks.shared.modeTick += 1
    }

    // MARK: 平滑滚动 PDF

    static func scrollView(of view: NSView?) -> NSScrollView? {
        guard let view else { return nil }
        if let s = view as? NSScrollView { return s }
        for sub in view.subviews { if let s = scrollView(of: sub) { return s } }
        return nil
    }

    /// 向下滚动 points 点（负数向上），用 duration 秒，缓动
    static func smoothScroll(_ ctl: PDFController?, by points: CGFloat, duration: Double) async {
        guard let sv = scrollView(of: ctl?.view), let doc = sv.documentView else { return }
        let clip = sv.contentView
        let start = clip.bounds.origin
        let sign: CGFloat = doc.isFlipped ? 1 : -1
        let steps = max(1, Int(duration * 60))
        // 和真实滚动一样发出实时滚动通知（对照模式靠它同步另一侧）
        NotificationCenter.default.post(name: NSScrollView.willStartLiveScrollNotification, object: sv)
        for i in 1...steps {
            let x = Double(i) / Double(steps)
            let ease = x < 0.5 ? 2 * x * x : 1 - pow(-2 * x + 2, 2) / 2
            clip.scroll(to: NSPoint(x: start.x, y: start.y + sign * points * CGFloat(ease)))
            sv.reflectScrolledClipView(clip)
            NotificationCenter.default.post(name: NSScrollView.didLiveScrollNotification, object: sv)
            await sleep(1.0 / 60)
        }
        NotificationCenter.default.post(name: NSScrollView.didEndLiveScrollNotification, object: sv)
    }

    /// 滚回文档开头（录制可见部分之前用）
    static func scrollToTop(_ ctl: PDFController?) async {
        guard let sv = scrollView(of: ctl?.view), let doc = sv.documentView else { return }
        let clip = sv.contentView
        let top = doc.isFlipped ? 0 : max(0, doc.frame.height - clip.bounds.height)
        clip.scroll(to: NSPoint(x: clip.bounds.origin.x, y: top))
        sv.reflectScrolledClipView(clip)
        NotificationCenter.default.post(name: NSScrollView.didLiveScrollNotification, object: sv)
        await sleep(0.3)
    }

    // MARK: 场景

    /// 预先放几篇论文进演示文献库（不录制）。列表里只需要标题和作者，不等 PDF 下载完
    static func seed(_ app: AppModel) async {
        let ids = ["2406.09246", "2410.24164", "2303.04137", "2307.15818"]
        for id in ids {
            app.addArxiv(id, reveal: false)
            await sleep(0.5)
        }
        await wait(timeout: 180, every: 1) { ids.allSatisfy { app.paper("arxiv-\($0)") != nil } }
        await sleep(3)
    }

    static let demoPaper = "1706.03762"
    static var demoPid: String { "arxiv-\(demoPaper)" }

    /// 一键导入：粘贴链接 → 添加 → 自动下载 PDF 与源码 → 打开原文
    static func importScene(_ app: AppModel) async {
        app.selection = []
        app.settings.showInspector = false
        await sleep(4.0)
        mark("click:import-field")
        await sleep(0.4)
        let url = "https://arxiv.org/abs/\(demoPaper)"
        mark("type-start")
        for k in 1...url.count {
            DemoHooks.shared.importText = String(url.prefix(k))
            await sleep(0.035)
        }
        mark("type-end")
        await sleep(0.6)
        mark("click:add")
        DemoHooks.shared.submitImport += 1
        await wait(timeout: 10) { app.paper(demoPid) != nil }
        mark("added")
        await wait(timeout: 900, every: 0.5) { !app.isRunning(demoPid, .download) && (app.paper(demoPid)?.hasSource ?? false) }
        mark("downloaded")
        await sleep(1.2)
        mark("click:mode-original")
        setMode(.original)
        await sleep(2.5)
        await smoothScroll(DemoHooks.shared.originalCtl, by: 700, duration: 2.2)
        await sleep(1.5)
    }

    /// 一键翻译：开始翻译 → 进度（加速）→ 中文 PDF
    static func translateScene(_ app: AppModel) async {
        app.selection = [demoPid]
        app.settings.showInspector = false
        await sleep(1.0)
        setMode(.translated)
        await sleep(1.8)
        mark("click:start-translate")
        app.translate(demoPid)
        await wait(timeout: 3600, every: 1) { app.paper(demoPid)?.translation.status == .done && !app.isRunning(demoPid, .translate) }
        mark("translated")
        await sleep(2.5)
        await smoothScroll(DemoHooks.shared.translatedCtl, by: 650, duration: 2.2)
        await sleep(2.0)
    }

    /// 对照阅读：左右对照按段落对齐滚动 → 逐段双语
    static func compareScene(_ app: AppModel) async {
        app.selection = [demoPid]
        app.settings.showInspector = false
        setMode(.sideBySide)
        await sleep(2.0)
        await scrollToTop(DemoHooks.shared.originalCtl)
        await sleep(1.0)
        setMode(.translated)
        await sleep(2.0)
        mark("click:mode-side")
        setMode(.sideBySide)
        await sleep(2.5)
        mark("scroll-1")
        await smoothScroll(DemoHooks.shared.originalCtl, by: 900, duration: 3.0)
        await sleep(1.2)
        mark("scroll-2")
        await smoothScroll(DemoHooks.shared.originalCtl, by: 1200, duration: 3.5)
        await sleep(1.5)
        mark("click:mode-bilingual")
        setMode(.bilingual)
        await sleep(4.5)
    }

    /// 领域追踪：选方向 → 搜索近期精选（加速）→ 看推荐理由
    static func radarScene(_ app: AppModel) async {
        let tid = "topic-agentic-robot"
        app.selection = []
        await sleep(1.0)
        mark("click:topic")
        app.sidebar = .topic(tid)
        await sleep(1.8)
        mark("click:search")
        app.radar.refresh(tid)
        await sleep(1.0)
        await wait(timeout: 1200, every: 0.5) { app.radar.running[tid] == nil }
        mark("searched")
        await sleep(2.5)
        let picks = app.radar.state(tid).items.filter { $0.status == .new }
        for (k, item) in picks.prefix(3).enumerated() {
            mark("click:item-\(k)")
            app.radar.selectedItem = item.id
            app.radar.markSeen(item.id, in: tid)
            await sleep(k == 0 ? 3.5 : 2.5)
        }
        await sleep(1.0)
    }
}
#endif
