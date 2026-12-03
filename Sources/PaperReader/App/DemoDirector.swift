#if DEMO
import AppKit
import PaperCore
import PDFKit
import SwiftUI
import WebKit

// 录制 README 演示动图用的自动演示脚本。只在带 DEMO 编译开关时编进去（scripts/demo/make_demo.sh），
// 平常打包的 App 里没有这段代码。
//
// 约定：
// - 环境变量 PR_DEMO=<场景>，PR_DEMO_DIR=<输出目录>，PR_DEMO_DARK=1 用深色外观；
// - 启动后把窗口固定为 1280×800 点，场景布置好后写 ready；等 go 出现后开始，结束时写 done；
// - 每一步写一行到 events.jsonl：{"t": 墙上时间, "e": 事件名}；
// - 录像里没有真的鼠标。脚本移动一个虚拟指针：位置逐帧写进 pointer.jsonl（合成时画上光标），
//   同时把移动事件发给经过的视图，所以悬停效果和画上去的光标完全同步。
//   坐标都以窗口左上角为原点，单位是点。

@Observable @MainActor
final class DemoHooks {
    static let shared = DemoHooks()
    var submitImport = 0
    /// 演示“远山随时辰变化”时用的钟
    var clock: Date?
}

/// SwiftUI 的悬停只认真的鼠标。演示时用它把虚拟指针的位置告诉视图，离开时给 nil
struct DemoHover: NSViewRepresentable {
    let move: (CGPoint?) -> Void
    final class Pad: NSView {
        var move: (CGPoint?) -> Void = { _ in }
        override var isFlipped: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func mouseMoved(with e: NSEvent) { move(convert(e.locationInWindow, from: nil)) }
        override func mouseExited(with e: NSEvent) { move(nil) }
    }
    func makeNSView(context: Context) -> Pad { Pad() }
    func updateNSView(_ v: Pad, context: Context) { v.move = move }
}

@MainActor
enum DemoDirector {
    static let env = ProcessInfo.processInfo.environment
    static var dir: URL { URL(fileURLWithPath: env["PR_DEMO_DIR"] ?? NSTemporaryDirectory()) }
    static let size = NSSize(width: 1280, height: 800)
    static var app: AppModel!
    static var started = false
    /// 垫在窗口后面的一块纸色：侧边栏是半透明的，这样录出来的颜色和桌面壁纸无关
    static var backdrop: NSWindow?

    static var window: NSWindow? { NSApp.windows.first { $0.isVisible && $0.frame.width > 900 && !($0 is NSPanel) && $0 !== backdrop } }
    static var root: NSView? { window?.contentView?.superview }

    static func start(_ model: AppModel) {
        guard !started, let scene = env["PR_DEMO"] else { return }
        started = true
        app = model
        NSApp.appearance = NSAppearance(named: env["PR_DEMO_DARK"] == nil ? .aqua : .darkAqua)
        Task { @MainActor in
            await sleep(1.0)
            if let w = window {
                if w.styleMask.contains(.fullScreen) { w.toggleFullScreen(nil); await sleep(1.5) }
                let vf = (w.screen ?? NSScreen.main!).visibleFrame
                w.setFrame(NSRect(x: vf.midX - size.width / 2, y: vf.midY - size.height / 2, width: size.width, height: size.height), display: true)
                w.ignoresMouseEvents = true      // 真的鼠标停在窗口上时，别弹出提示或触发悬停
                let b = NSWindow(contentRect: w.frame.insetBy(dx: -60, dy: -60), styleMask: .borderless, backing: .buffered, defer: false)
                b.backgroundColor = NSColor(name: nil) { $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? NSColor(srgbRed: 0.13, green: 0.125, blue: 0.12, alpha: 1) : NSColor(srgbRed: 0.965, green: 0.945, blue: 0.905, alpha: 1) }
                b.level = NSWindow.Level(rawValue: -1)
                b.ignoresMouseEvents = true
                b.isReleasedWhenClosed = false
                b.orderFront(nil)
                backdrop = b
            }
            let previous = await activate()
            await sleep(0.4)
            switch scene {
            case "seed": NSApp.hide(nil); await go(); await seed()
            case "import": await importScene()
            case "home": await homeScene()
            case "stars": await starsScene()
            case "compare": await compareScene()
            case "read": await readScene()
            case "chat": await chatScene()
            case "find": await findScene()
            case "radar": await radarScene()
            case "stills": await stillScene()
            default: mark("unknown-scene")
            }
            mark("end")
            app.store.flush()
            touch("done")
            previous?.activate()
        }
    }

    // MARK: 和调度脚本的约定

    static func touch(_ name: String) { try? Data().write(to: dir.appendingPathComponent(name)) }

    /// 布置好了：告诉调度脚本可以开始录，等它开始
    static func go() async {
        touch("ready")
        while !FileManager.default.fileExists(atPath: dir.appendingPathComponent("go").path) { await sleep(0.1) }
        mark("start")
    }

    private static func append(_ file: String, _ line: String) {
        let url = dir.appendingPathComponent(file)
        if let h = try? FileHandle(forWritingTo: url) {
            h.seekToEndOfFile(); h.write(Data((line + "\n").utf8)); try? h.close()
        } else {
            try? Data((line + "\n").utf8).write(to: url)
        }
    }

    static func mark(_ e: String) { append("events.jsonl", "{\"t\": \(Date().timeIntervalSince1970), \"e\": \"\(e)\"}") }

    static func sleep(_ s: Double) async { try? await Task.sleep(nanoseconds: UInt64(max(0, s) * 1e9)) }

    @discardableResult
    static func wait(_ timeout: Double, every: Double = 0.2, _ cond: () -> Bool) async -> Bool {
        let end = Date().addingTimeInterval(timeout)
        while Date() < end {
            if cond() { return true }
            await sleep(every)
        }
        return cond()
    }

    /// 等用户停手几秒再把演示窗口放到前台（窗口在前台，颜色才是平常的样子）。返回原来在前台的 app，演示完还给它
    static func activate() async -> NSRunningApplication? {
        let old = NSWorkspace.shared.frontmostApplication
        let any = CGEventType(rawValue: ~0)!
        await wait(90) { CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: any) > 2.5 }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
        await wait(2, every: 0.1) { NSApp.isActive }
        mark(NSApp.isActive ? "active" : "inactive")
        return old?.processIdentifier == ProcessInfo.processInfo.processIdentifier ? nil : old
    }

    // MARK: 虚拟指针

    static var at = CGPoint(x: 660, y: 640)
    private static var inside: Set<ObjectIdentifier> = []

    static func log(_ kind: String) {
        append("pointer.jsonl", String(format: "{\"t\": %.4f, \"x\": %.1f, \"y\": %.1f, \"k\": \"%@\"}", Date().timeIntervalSince1970, at.x, at.y, kind))
    }

    /// 窗口左上角为原点的点 → 窗口坐标
    static func inWindow(_ p: CGPoint) -> NSPoint { NSPoint(x: p.x, y: (window?.frame.height ?? size.height) - p.y) }

    /// 视图里的一点在窗口里的位置（默认取中心）
    static func spot(_ v: NSView?, _ p: NSPoint? = nil) -> CGPoint {
        guard let v, let w = window else { return at }
        var q = v.convert(p ?? NSPoint(x: v.bounds.midX, y: v.bounds.midY), to: nil)
        if let other = v.window, other !== w {
            let s = other.convertPoint(toScreen: q)
            q = w.convertPoint(fromScreen: s)
        }
        return CGPoint(x: q.x, y: w.frame.height - q.y)
    }

    static func all(_ v: NSView?, _ ok: (NSView) -> Bool) -> [NSView] {
        guard let v else { return [] }
        return (ok(v) ? [v] : []) + v.subviews.flatMap { all($0, ok) }
    }
    static func named(_ name: String, in v: NSView? = nil) -> [NSView] { all(v ?? root) { String(describing: type(of: $0)).contains(name) } }

    static func event(_ t: NSEvent.EventType, _ p: CGPoint, clicks: Int = 1) -> NSEvent? {
        guard let w = window else { return nil }
        return NSEvent.mouseEvent(with: t, location: inWindow(p), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                  windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: t == .mouseMoved ? 0 : clicks, pressure: t == .leftMouseDown ? 1 : 0)
    }

    /// 会响应鼠标移动的视图
    static func listeners() -> [NSView] {
        all(root) { v in
            guard !v.isHiddenOrHasHiddenAncestor else { return false }
            if v is ReaderPDFView || v is StarPad || v is DemoHover.Pad { return true }
            let n = String(describing: type(of: v))
            return !v.trackingAreas.isEmpty && (n.contains("Hosting") || n.contains("Platform"))
        }
    }

    static func hover(_ views: [NSView]) {
        guard let e = event(.mouseMoved, at) else { return }
        let p = e.locationInWindow
        for v in views where v.window != nil {
            let id = ObjectIdentifier(v), over = v.bounds.contains(v.convert(p, from: nil))
            if over { inside.insert(id); v.mouseMoved(with: e) } else if inside.remove(id) != nil { v.mouseExited(with: e) }
        }
    }

    static func ease(_ x: Double) -> Double { x < 0.5 ? 4 * x * x * x : 1 - pow(-2 * x + 2, 3) / 2 }

    /// 沿略弯的弧线移动到一点
    static func glide(to p: CGPoint, _ seconds: Double = 0.7, bend: CGFloat = 0.12, during: ((CGPoint) -> Void)? = nil) async {
        let a = at, views = listeners(), began = Date()
        let d = CGPoint(x: p.x - a.x, y: p.y - a.y), c = CGPoint(x: (a.x + p.x) / 2 + d.y * bend, y: (a.y + p.y) / 2 - d.x * bend)
        while true {
            let x = min(1, Date().timeIntervalSince(began) / max(0.01, seconds)), u = CGFloat(ease(x)), v = 1 - u
            at = CGPoint(x: v * v * a.x + 2 * v * u * c.x + u * u * p.x, y: v * v * a.y + 2 * v * u * c.y + u * u * p.y)
            log("move")
            hover(views)
            during?(at)
            if x >= 1 { break }
            await sleep(1.0 / 60)
        }
    }

    /// 停在原地，手稍微动一动（靠鼠标移动触发的效果需要）
    static func rest(_ seconds: Double, jitter: CGFloat = 0.6) async {
        let a = at, views = listeners(), began = Date()
        while Date().timeIntervalSince(began) < seconds {
            let t = Date().timeIntervalSince(began)
            at = CGPoint(x: a.x + CGFloat(sin(t * 2.1)) * jitter, y: a.y + CGFloat(cos(t * 1.7) - 1) * jitter)
            hover(views)
            log("move")
            await sleep(1.0 / 30)
        }
        at = a
    }

    /// 点一下：画出按下和波纹，然后做真正的动作
    static func press(_ name: String, _ action: () -> Void) async {
        mark("click:" + name)
        log("down")
        await sleep(0.09)
        log("up")
        action()
    }

    static func hide() { log("hide") }

    // MARK: 找界面元素

    static func segment(_ title: String) -> CGPoint {
        for case let s as NSSegmentedControl in all(root, { $0 is NSSegmentedControl }) {
            guard let i = (0..<s.segmentCount).first(where: { s.label(forSegment: $0) == title }) else { continue }
            return spot(s, NSPoint(x: s.bounds.width * (CGFloat(i) + 0.5) / CGFloat(s.segmentCount), y: s.bounds.midY))
        }
        return at
    }

    /// 按文字找 SwiftUI 画的按钮、列表行等（走辅助功能的树），返回中心位置
    static func label(_ text: String, exact: Bool = false) -> CGPoint? {
        guard let w = window, let frame = named(text, under: w, exact, 0) else { return nil }
        let p = w.convertPoint(fromScreen: NSPoint(x: frame.midX, y: frame.midY))
        return CGPoint(x: p.x, y: w.frame.height - p.y)
    }
    private static func named(_ text: String, under e: Any, _ exact: Bool, _ depth: Int) -> NSRect? {
        guard depth < 60, let a = e as? NSAccessibilityProtocol else { return nil }
        let names = [a.accessibilityLabel(), a.accessibilityTitle(), a.accessibilityValue() as? String].compactMap { $0 }
        if !(e is NSWindow), names.contains(where: { exact ? $0 == text : $0.contains(text) }) {
            let f = a.accessibilityFrame()
            if f.width > 2, f.width < 700, f.height > 2, f.height < 260 { return f }
        }
        for c in a.accessibilityChildren() ?? [] { if let f = named(text, under: c, exact, depth + 1) { return f } }
        return nil
    }

    /// SwiftUI 的 List 底下是表格：从左数第几个列表、第几行（分组标题也算一行）在哪里
    static func row(_ i: Int, list k: Int) -> CGPoint? {
        let lists = all(root) { $0 is NSTableView && $0.window != nil && !$0.isHiddenOrHasHiddenAncestor }
            .compactMap { $0 as? NSTableView }
            .sorted { $0.convert($0.visibleRect, to: nil).minX < $1.convert($1.visibleRect, to: nil).minX }
        guard k < lists.count, i >= 0, i < lists[k].numberOfRows else { return nil }
        let r = lists[k].convert(lists[k].rect(ofRow: i), to: nil)
        return CGPoint(x: r.midX, y: (window?.frame.height ?? size.height) - r.midY)
    }

    static func field(_ placeholder: String) -> NSTextField? {
        (all(root) { ($0 as? NSTextField)?.placeholderString?.contains(placeholder) == true || ($0 as? NSTextField)?.placeholderAttributedString?.string.contains(placeholder) == true }).first as? NSTextField
    }

    /// 真的往输入框里一个字一个字地打
    static func write(_ text: String, into f: NSTextField?, each: Double = 0.04) async {
        guard let f, let w = f.window else { return }
        w.makeFirstResponder(f)
        for c in text {
            (f.currentEditor() as? NSTextView)?.insertText(String(c), replacementRange: NSRange(location: NSNotFound, length: 0))
            await sleep(each)
        }
    }

    // MARK: 论文

    static func open(_ id: String, _ mode: ReadingMode) async -> ReaderSession {
        app.selection = [id]
        await sleep(0.5)
        let s = app.readerSession(for: id)
        s.mode = mode
        let ctl = mode == .original ? s.originalCtl : s.translatedCtl
        if mode.isPDF { await wait(10) { ctl.pageCount > 0 && !ctl.isLoading } }
        await sleep(0.6)
        return s
    }

    /// 滚动距离用的是文档坐标，和窗口的点有一个比例：来回滚一小段量出来
    private static var gain: [ObjectIdentifier: CGFloat] = [:]
    static func calibrate(_ ctl: PDFController, page: Int, _ text: String) async {
        guard let a = find(ctl, page: page, text) else { return }
        await scroll(ctl, by: 80, 0.15)
        await sleep(0.1)
        if let b = find(ctl, page: page, text), abs(a.from.y - b.from.y) > 4 { gain[ObjectIdentifier(ctl)] = 80 / (a.from.y - b.from.y) }
        await scroll(ctl, by: -80, 0.15)
        await sleep(0.1)
    }
    /// 把页面上的一段文字滚到窗口里 y 的高度
    static func bring(_ ctl: PDFController, page: Int, _ text: String, to y: CGFloat, _ seconds: Double = 0.5) async {
        guard let f = find(ctl, page: page, text) else { return mark("missing") }
        await scroll(ctl, by: (f.from.y - y) * (gain[ObjectIdentifier(ctl)] ?? 1), seconds)
    }

    static func scrollView(of view: NSView?) -> NSScrollView? { all(view) { $0 is NSScrollView }.first as? NSScrollView }

    /// 向下滚动 points 点（负数向上），缓动。和真实滚动一样发出实时滚动通知（对照模式靠它同步另一侧）
    static func scroll(_ ctl: PDFController, by points: CGFloat, _ duration: Double) async {
        guard let sv = scrollView(of: ctl.view), let doc = sv.documentView else { return }
        let clip = sv.contentView, start = clip.bounds.origin, sign: CGFloat = doc.isFlipped ? 1 : -1, began = Date()
        NotificationCenter.default.post(name: NSScrollView.willStartLiveScrollNotification, object: sv)
        while true {
            let x = min(1, Date().timeIntervalSince(began) / duration)
            clip.scroll(to: NSPoint(x: start.x, y: start.y + sign * points * CGFloat(x < 0.5 ? 2 * x * x : 1 - pow(-2 * x + 2, 2) / 2)))
            sv.reflectScrolledClipView(clip)
            NotificationCenter.default.post(name: NSScrollView.didLiveScrollNotification, object: sv)
            if x >= 1 { break }
            await sleep(1.0 / 60)
        }
        NotificationCenter.default.post(name: NSScrollView.didEndLiveScrollNotification, object: sv)
    }

    /// 页面上一段文字（从 a 的开头到 b 的结尾）：两端在窗口里的位置。用查找来定位，page.string 的下标和实际位置对不上
    static func find(_ ctl: PDFController, page: Int, _ a: String, _ b: String? = nil) -> (from: CGPoint, to: CGPoint, pageFrom: CGPoint, page: PDFPage)? {
        guard let v = ctl.view, let doc = v.document, let p = doc.page(at: page) else { return nil }
        func rects(_ t: String) -> [CGRect] { doc.findString(t, withOptions: []).filter { $0.pages.first === p }.compactMap { $0.selectionsByLine().first?.bounds(for: p) } }
        guard let r0 = rects(a).first else { return nil }
        let last = b.map { t in rects(t).first { $0.midY < r0.midY - 2 || ($0.midY < r0.midY + 2 && $0.minX > r0.minX) } } ?? r0
        guard let r1 = last else { return nil }
        let q0 = CGPoint(x: r0.minX + 0.5, y: r0.midY), q1 = CGPoint(x: r1.maxX - 0.5, y: r1.midY)
        return (spot(v, v.convert(q0, from: p)), spot(v, v.convert(q1, from: p)), q0, p)
    }

    /// 离一段文字最近的引用链接在窗口里的位置
    static func link(_ ctl: PDFController, near f: (from: CGPoint, to: CGPoint, pageFrom: CGPoint, page: PDFPage)) -> CGPoint? {
        guard let v = ctl.view else { return nil }
        return f.page.annotations.filter { ReaderPDFView.internalDestination($0) != nil }
            .map { spot(v, v.convert(CGPoint(x: $0.bounds.midX, y: $0.bounds.midY), from: f.page)) }
            .min { hypot($0.x - f.to.x, ($0.y - f.to.y) * 3) < hypot($1.x - f.to.x, ($1.y - f.to.y) * 3) }
    }

    /// 按住拖动，选中一段文字
    static func drag(_ ctl: PDFController, _ f: (from: CGPoint, to: CGPoint, pageFrom: CGPoint, page: PDFPage), _ seconds: Double = 1.0) async {
        guard let v = ctl.view else { return }
        await glide(to: f.from, 0.7)
        log("down")
        await glide(to: f.to, seconds, bend: 0) { p in
            guard let w = window else { return }
            let q = v.convert(NSPoint(x: p.x, y: w.frame.height - p.y), from: nil)
            if let sel = f.page.selection(from: f.pageFrom, to: v.convert(q, to: f.page)) { v.setCurrentSelection(sel, animate: false) }
        }
        log("up")
        v.window?.makeFirstResponder(v)
        ctl.coordinator?.selectionFinished()
    }

    /// 选中工具条上某个按钮的位置（x 从工具条左边算）
    static func bar(_ ctl: PDFController, _ x: CGFloat) -> CGPoint {
        guard let r = ctl.selectionAnchor, let v = ctl.view else { return at }
        let s = NSHostingView(rootView: SelectionBar(ctl: ctl, translated: true)).fittingSize
        let left = min(max(6, r.midX - s.width / 2), max(6, v.bounds.width - s.width - 6)), above = r.minY - s.height - 8
        let top = max(6, above >= 6 ? above : min(r.maxY + 8, v.bounds.height - s.height - 6)), o = spot(v, NSPoint(x: 0, y: v.isFlipped ? 0 : v.bounds.height))
        return CGPoint(x: o.x + left + x, y: o.y + top + s.height / 2)
    }
}
#endif
