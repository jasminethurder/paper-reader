#if DEMO
import AppKit
import PaperCore
import PDFKit
import SwiftUI
import WebKit

// 各个演示场景。每个场景先把界面布置好，再 go() 开始录制

extension DemoDirector {
    static let attention = "1706.03762"
    static var attentionId: String { "arxiv-\(attention)" }

    // MARK: 示例文献库（不录制）

    /// 公开的经典论文，按方向放进文件夹。只下载原文，不翻译
    static let shelves: [(folder: String, parent: String?, icon: String, color: String, ids: [String])] = [
        ("具身智能", nil, "figure.walk", "#B5543A", []),
        ("视觉语言动作模型", "具身智能", "hand.raised", "#C08A3E", ["2406.09246", "2410.24164", "2307.15818", "2405.12213", "2212.06817", "2303.03378"]),
        ("模仿学习", "具身智能", "arrow.triangle.2.circlepath", "#6E8B5B", ["2303.04137", "2304.13705", "2402.10329"]),
        ("大模型", nil, "text.bubble", "#4A6FA5", ["1810.04805", "2005.14165", "2201.11903", "2203.02155", "2210.03629", "2302.13971"]),
        ("视觉", nil, "eye", "#7A5C99", ["1512.03385", "2010.11929", "2103.00020", "2304.02643", "2304.07193", "2006.11239"]),
    ]

    static func seed() async {
        app.settings.autoTranslate = false
        app.settings.autoSummarize = false
        for old in app.index.collections.map(\.id) { app.index.removeFolder(old) }
        var made: [String: String] = [:]
        for s in shelves {
            let c = PaperCollection(name: s.folder, icon: s.icon, colorHex: s.color, parentId: s.parent.flatMap { made[$0] })
            app.addFolder(c)
            made[s.folder] = c.id
        }
        let pairs = shelves.flatMap { s in s.ids.map { ($0, made[s.folder]!) } }
        for (id, c) in pairs {
            if app.paper("arxiv-\(id)") == nil { app.addArxiv(id, collection: c, reveal: false) }
            else {
                app.update("arxiv-\(id)") { $0.collections = [c] }
                if app.needsDownload("arxiv-\(id)") { app.download("arxiv-\(id)") }
            }
            await sleep(0.3)
        }
        let ids = pairs.map { "arxiv-\($0.0)" }
        await wait(5400, every: 2) { ids.allSatisfy { !app.isRunning($0, .download) && app.hasOriginal($0) } }
        mark("downloaded")
        // 出处是后台查的
        await wait(240, every: 2) { ids.allSatisfy { app.paper($0)?.publication?.checkedAt != nil } }
        mark("venues")
        arrange()
        await sleep(2)
    }

    /// 像用了一阵子的文献库：有的在读，有的读完了
    static func arrange() {
        for p in app.papers where p.id != attentionId { app.update(p.id) { $0.status = .unread; $0.readProgress = nil; $0.lastOpenedAt = nil; $0.starred = false } }
        let reading: [(String, Double, Double)] = [("2410.24164", 0.42, 2), ("2304.13705", 0.18, 5), ("2010.11929", 0.67, 26), ("2406.09246", 0.31, 49), ("2210.03629", 0.08, 75)]
        for (id, progress, hours) in reading {
            app.update("arxiv-\(id)") { $0.status = .reading; $0.readProgress = progress; $0.lastOpenedAt = Date().addingTimeInterval(-hours * 3600) }
        }
        for id in ["1512.03385", "1810.04805", "2303.04137", "2006.11239"] { app.update("arxiv-\(id)") { $0.status = .finished; $0.readProgress = 1 } }
        for id in ["2410.24164", "1512.03385"] { app.update("arxiv-\(id)") { $0.starred = true } }
        app.tabs = ReaderTabs()
        app.selection = []
        app.grouping = .folder
    }

    // MARK: 一键导入 → 一键翻译

    static func importScene() async {
        // PR_DEMO_DRY=1：只走一遍导入，不翻译（改了脚本之后先试这个，不费 Codex 额度）
        let dry = env["PR_DEMO_DRY"] != nil
        app.settings.autoTranslate = !dry
        app.settings.autoSummarize = !dry
        arrange()
        app.settings.showInspector = false
        app.settings.landscape = .day
        DemoHooks.shared.clock = Calendar.current.date(bySettingHour: 10, minute: 20, second: 0, of: Date())
        app.homeTab = .desk
        app.grouping = .none
        await sleep(2.5)
        let f = field("arXiv 链接")
        at = CGPoint(x: 1000, y: 600)
        await go()
        await sleep(1.2)
        await glide(to: spot(f, NSPoint(x: 60, y: (f?.bounds.midY ?? 0))), 0.8)
        await press("import-field") { f.map { _ = $0.window?.makeFirstResponder($0) } }
        await sleep(0.25)
        await write("https://arxiv.org/abs/\(attention)", into: f, each: 0.035)
        await sleep(0.35)
        await glide(to: CGPoint(x: spot(f, NSPoint(x: f?.bounds.maxX ?? 0, y: f?.bounds.midY ?? 0)).x + 34, y: spot(f).y), 0.55)
        await press("add") { DemoHooks.shared.submitImport += 1 }
        mark("added")
        await glide(to: CGPoint(x: 1010, y: 620), 0.9)
        await wait(900, every: 0.1) { !app.isRunning(attentionId, .download) && (app.paper(attentionId)?.hasSource ?? false) }
        mark("downloaded")
        await sleep(2.2)
        let s = app.readerSession(for: attentionId)
        await glide(to: segment("原文"), 0.7)
        await press("original") { s.mode = .original }
        await sleep(1.6)
        await glide(to: CGPoint(x: 940, y: 520), 0.6)
        await scroll(s.originalCtl, by: 420, 1.6)
        await sleep(0.8)
        mark("read")
        if dry { return }
        await glide(to: segment("中文"), 0.7)
        await press("translated") { s.mode = .translated }
        await sleep(2.5)
        mark("progress")
        await glide(to: CGPoint(x: 1010, y: 640), 0.8)
        await wait(3600, every: 0.1) { app.paper(attentionId)?.translation.status == .done && !app.isRunning(attentionId, .translate) }
        mark("translated")
        await sleep(2.6)
        mark("pdf")
        await scroll(s.translatedCtl, by: 560, 2.2)
        await sleep(1.0)
        mark("pdf-end")
        // 精读也等它写完，后面的场景要用
        await wait(900, every: 0.5) { !app.isRunning(attentionId, .summary) && !app.isRunning(attentionId, .brief) }
        app.update(attentionId) { $0.collections = app.index.collections.filter { $0.name == "大模型" }.map(\.id) }
    }

    // MARK: 案头 → 书架 → 翻书

    static func homeScene() async {
        arrange()
        app.settings.showInspector = false
        app.settings.landscape = .auto
        func clock(_ h: Int, _ m: Int) { DemoHooks.shared.clock = Calendar.current.date(bySettingHour: h, minute: m, second: 0, of: Date()) }
        app.homeTab = .shelf
        await sleep(2.5)          // 封面先画好
        for h in [6, 11, 18, 22] { clock(h, 20); app.homeTab = .desk; await sleep(2.0) }
        clock(6, 20)
        await sleep(2.0)
        at = CGPoint(x: 1010, y: 470)
        await go()
        mark("dawn")
        await sleep(1.8)
        for (name, h) in [("day", 11), ("dusk", 18), ("night", 22)] { mark(name); clock(h, 20); await sleep(1.7) }
        mark("desk-end")
        await glide(to: segment("书架"), 0.8)
        await press("shelf") { app.homeTab = .shelf }
        await sleep(1.5)
        let books = named("Clear").filter { $0.bounds.width > 90 }.sorted { spot($0).y == spot($1).y ? spot($0).x < spot($1).x : spot($0).y < spot($1).y }
        func over(_ b: NSView) -> [CGPoint] { let c = spot(b); return [CGPoint(x: c.x - 38, y: c.y - 46), CGPoint(x: c.x + 40, y: c.y + 10)] }
        mark("tilt")
        for i in [0, 2, 4] where books.indices.contains(i) { for p in over(books[i]) { await glide(to: p, 0.5) } }
        await sleep(0.2)
        mark("tilt-end")
        // 指针最后停在第五本上：书架的顺序和列表分组的顺序一样
        let order = app.grouping.groups(app.visiblePapers, index: app.index, scope: nil).flatMap(\.papers)
        if books.indices.contains(4), order.indices.contains(4) { await press("book") { app.openBook(order[4], from: books[4].convert(books[4].bounds, to: nil)) } }
        await sleep(3.4)
        mark("opened")
        await sleep(0.8)
    }

    // MARK: 星图

    static func starsScene() async {
        arrange()
        app.settings.showInspector = false
        // 收起侧边栏，列表拉窄一点，星图大一些
        NSApp.sendAction(#selector(NSSplitViewController.toggleSidebar(_:)), to: nil, from: nil)
        await sleep(1)
        if let v = all(root, { ($0 as? NSSplitView).map { $0.isVertical && $0.arrangedSubviews.count > 1 } ?? false }).first as? NSSplitView {
            mark("split-" + v.arrangedSubviews.map { "\(Int($0.frame.width))" }.joined(separator: "-"))
            v.setPosition(250, ofDividerAt: v.arrangedSubviews.count - 2)
        }
        window?.makeFirstResponder(nil)      // 收起侧边栏后焦点会跳到搜索框
        app.homeTab = .stars
        await sleep(6)            // 先把参考文献读完
        app.homeTab = .shelf
        await sleep(2)
        at = CGPoint(x: 980, y: 520)
        await go()
        await sleep(0.6)
        await glide(to: segment("星图"), 0.7)
        await press("stars") { app.homeTab = .stars }
        await sleep(2.6)
        mark("map")
        guard let pad = named("StarPad").first as? StarPad else { return }
        // 停在几颗星上看它们和谁有关，再点开一颗
        for (k, id) in ["arxiv-2303.04137", attentionId].enumerated() {
            guard let p = pad.place(of: id) else { continue }
            await glide(to: spot(pad, p), 0.9)
            await rest(k == 0 ? 2.0 : 2.4)
            mark("hover-\(k)")
        }
        if let p = pad.place(of: attentionId) {
            await press("star") { tap(pad, p) }
            await rest(2.8)
        }
        mark("card-end")
    }

    static func tap(_ pad: StarPad, _ p: NSPoint) {
        let q = spot(pad, p)
        event(.leftMouseDown, q).map { pad.mouseDown(with: $0) }
        event(.leftMouseUp, q).map { pad.mouseUp(with: $0) }
    }

    // MARK: 对照阅读

    static func clearMarks() {
        let store = app.annotationStore(for: attentionId, doc: "translated")
        for h in store.items { store.remove(h.id) }
    }

    static func compareScene() async {
        app.settings.showInspector = false
        clearMarks()
        let s = await open(attentionId, .sideBySide)
        app.focusReading = true
        await sleep(1.5)
        await wait(20) { s.originalCtl.alignedAnchors > 0 && s.translatedCtl.paragraphs != nil && s.originalCtl.paragraphs != nil }
        s.originalCtl.go(to: 0)
        await sleep(0.6)
        await calibrate(s.originalCtl, page: 0, "Abstract")
        s.mode = .translated
        await sleep(0.8)
        s.translatedCtl.go(to: 0)
        await sleep(1.2)
        at = CGPoint(x: 900, y: 560)
        await go()
        await sleep(1.0)
        await glide(to: segment("对照"), 0.7)
        await press("side") { s.mode = .sideBySide }
        await sleep(1.8)
        mark("side")
        // 停在左边一段上，右边对应的段落跟着标出
        if let f = find(s.originalCtl, page: 0, "The dominant sequence") { await glide(to: CGPoint(x: f.from.x + 190, y: f.from.y + 30), 0.9, bend: 0.05) }
        await rest(1.6)
        mark("hover-end")
        await bring(s.originalCtl, page: 3, "Figure 2", to: 300, 4.6)
        mark("scroll-end")
        if let f = find(s.originalCtl, page: 3, "While for small values") ?? find(s.originalCtl, page: 3, "The two most commonly") { await glide(to: CGPoint(x: f.from.x + 120, y: f.from.y + 14), 0.8, bend: 0.05) }
        await rest(1.8)
        mark("hover2-end")
        await glide(to: segment("双语"), 0.8)
        await press("bilingual") { s.mode = .bilingual }
        await sleep(1.6)
        mark("bilingual")
        await sleep(1.4)
        if let web = all(root, { $0 is WKWebView && !$0.isHiddenOrHasHiddenAncestor }).last as? WKWebView {
            // 往下滚一段，看到公式和图
            let js = "(() => { const f0 = document.querySelector('img.fig'), go = f0 ? f0.getBoundingClientRect().top - 120 : 1900, ms = 3200, t0 = performance.now(), y = window.scrollY; const f = (t) => { const x = Math.min(1, (t - t0) / ms), e = x < .5 ? 2 * x * x : 1 - Math.pow(-2 * x + 2, 2) / 2; window.scrollTo(0, y + go * e); if (x < 1) requestAnimationFrame(f); }; requestAnimationFrame(f); })()"
            web.evaluateJavaScript(js, completionHandler: nil)
            await sleep(5.2)
        }
        mark("bilingual-end")
    }

    // MARK: 边读边查

    static func readScene() async {
        arrange()
        app.settings.showInspector = false
        app.settings.hoverParagraph = true
        clearMarks()
        let s = await open(attentionId, .translated), ctl = s.translatedCtl
        app.focusReading = true
        await sleep(1.0)
        ctl.go(to: 1)
        await wait(20) { ctl.canPeek }
        await sleep(0.8)
        // 从“3 模型架构”读起
        await calibrate(ctl, page: 1, "背景")
        await bring(ctl, page: 1, "大多数性能较强", to: 150)
        await sleep(0.8)
        at = CGPoint(x: 930, y: 640)
        await go()
        await sleep(0.8)
        mark("steps")
        if let f = find(ctl, page: 1, "每层包含两个子层", "全连接前馈网络") {
            await drag(ctl, f, 1.1)
            mark("bar")
            await sleep(0.8)
            await glide(to: bar(ctl, 16.5), 0.5)
            await press("highlight") { ctl.apply(.highlight(HighlightColor.all[0].hex)) }
            await sleep(0.9)
        }
        mark("highlight-end")
        // ⌥ 点一段，看原文
        if let f = find(ctl, page: 1, "解码器也由") {
            await glide(to: CGPoint(x: f.from.x + 60, y: f.from.y), 0.8)
            await rest(0.4)
            await press("peek") { ctl.coordinator?.peek(page: f.page, point: CGPoint(x: f.pageFrom.x + 60, y: f.pageFrom.y)) }
            await rest(2.8)
        }
        mark("peek-end")
        for w in NSApp.windows where w !== window && w !== backdrop && w.isVisible { w.close() }
        await sleep(0.4)
        // 停在引用 [11] 上：ResNet，文献库里已经有
        if let f = find(ctl, page: 1, "分别设置残差连接") ?? find(ctl, page: 1, "设置残差连接"), let p = link(ctl, near: f) {
            await glide(to: p, 0.9)
            mark("cite")
            await rest(3.2, jitter: 0.3)
        }
        mark("cite-end")
    }

    // MARK: 论文对话

    static func chatScene() async {
        // 从空的对话开始
        let f0 = app.files(attentionId)
        for u in [f0.chat, f0.chatArchive] where u.path.contains("/build/demo/") { try? FileManager.default.removeItem(at: u) }
        app.settings.showInspector = true
        let s = await open(attentionId, .translated)
        s.tab = .chat
        app.focusReading = true
        let c = app.chatSession(for: attentionId)
        await wait(60) { app.codexState.isReady }
        await sleep(2.5)
        let f = field("向 Codex 提问")
        at = CGPoint(x: 700, y: 560)
        await go()
        await sleep(0.8)
        await glide(to: spot(f, NSPoint(x: 50, y: f?.bounds.midY ?? 0)), 0.7)
        await press("question") { f.map { _ = $0.window?.makeFirstResponder($0) } }
        await write("为什么点积要除以 √d_k？", into: f, each: 0.07)
        await sleep(0.4)
        mark("send")
        (f?.currentEditor() as? NSTextView)?.insertNewline(nil)
        await wait(20) { c.isResponding }
        await wait(300, every: 0.1) { !c.isResponding }
        mark("answered")
        await sleep(2.0)
        if let web = all(root, { $0 is WKWebView && !$0.isHiddenOrHasHiddenAncestor }).last as? WKWebView {
            let js = "(() => { const b = [...document.querySelectorAll('.src')].filter((x) => !x.classList.contains('missing')).pop(); if (!b) return ''; b.scrollIntoView({block: 'center'}); const r = b.getBoundingClientRect(); return (r.left + r.width / 2) + ',' + (r.top + r.height / 2); })()"
            let r: String = await withCheckedContinuation { k in web.evaluateJavaScript(js) { r, _ in k.resume(returning: r as? String ?? "") } }
            let xy = r.split(separator: ",").compactMap { Double($0) }
            if xy.count == 2 {
                await sleep(0.5)
                await glide(to: spot(web, NSPoint(x: xy[0], y: web.isFlipped ? xy[1] : web.bounds.height - xy[1])), 0.8)
                await press("source") { web.evaluateJavaScript("[...document.querySelectorAll('.src')].filter((x) => !x.classList.contains('missing')).pop().click()", completionHandler: nil) }
                await rest(2.8)
            }
        }
        mark("source-end")
    }

    // MARK: 快速查找

    static func findScene() async {
        arrange()
        app.settings.showInspector = false
        app.settings.landscape = .dusk
        DemoHooks.shared.clock = Calendar.current.date(bySettingHour: 18, minute: 20, second: 0, of: Date())
        app.homeTab = .desk
        // 先把全文缓存提取好
        await LibraryTextIndex.shared.search("diffusion", papers: app.papers.map { (id: $0.id, files: app.files($0.id)) }) { _ in }
        await sleep(2)
        func show() {
            QuickOpenPanel.toggle { QuickOpenState(model: app, reader: nil, openPaperWindow: { _ in }, openMain: {}, openSettings: {}) }
        }
        func input() -> NSTextField? { NSApp.windows.filter { $0 is NSPanel && $0.isVisible }.lazy.compactMap { all($0.contentView) { $0 is NSTextField }.first as? NSTextField }.first }
        at = CGPoint(x: 1000, y: 620)
        await go()
        await sleep(1.0)
        mark("open")
        show()
        await sleep(0.9)
        mark("pinyin")
        await write("zyl", into: input(), each: 0.12)
        await sleep(1.8)
        mark("clear")
        (input()?.currentEditor() as? NSTextView).map { $0.selectAll(nil); $0.insertText("", replacementRange: $0.selectedRange()) }
        await sleep(0.4)
        mark("text")
        await write("action chunking", into: input(), each: 0.06)
        await sleep(2.4)
        mark("pick")
        QuickOpenPanel.state?.run()
        await sleep(3.2)
        mark("picked")
    }

    // MARK: 领域追踪

    static func radarScene() async {
        let tid = "topic-vla-wam"
        arrange()
        app.settings.showInspector = false
        app.homeTab = .desk
        app.settings.landscape = .day
        DemoHooks.shared.clock = Calendar.current.date(bySettingHour: 10, minute: 20, second: 0, of: Date())
        await wait(60) { app.codexState.isReady }
        await sleep(1.0)
        at = CGPoint(x: 520, y: 560)
        await go()
        await sleep(0.8)
        await glide(to: CGPoint(x: 112, y: 465), 0.8)
        await press("topic") { app.sidebar = .topic(tid) }
        await sleep(1.6)
        mark("topic")
        await glide(to: CGPoint(x: 306, y: 138), 0.8)
        if env["PR_DEMO_DRY"] != nil {
            mark("rows-\(row(0, list: 0).map { "\($0)" } ?? "nil")-\(row(0, list: 1).map { "\($0)" } ?? "nil")")
            await sleep(1)
            return
        }
        await press("search") { app.radar.refresh(tid) }
        await sleep(1.0)
        await wait(1200, every: 0.2) { app.radar.running[tid] == nil }
        mark("searched")
        await sleep(2.4)
        // 列表里先是官方动态和新模型，再是论文；各有一行分组标题，最上面还有一段“近期动态”
        let st = app.radar.state(tid), new = st.items.filter { $0.status == .new }
        let others = new.filter { $0.kind != .paper }, papers = new.filter { $0.kind == .paper }
        let top = st.overview == nil ? 0 : 2, split = !others.isEmpty && !papers.isEmpty
        func line(_ it: RadarItem) -> Int {
            if it.kind != .paper { return top + (split ? 1 : 0) + (others.firstIndex { $0.id == it.id } ?? 0) }
            return top + (split ? others.count + 2 : 0) + (papers.firstIndex { $0.id == it.id } ?? 0)
        }
        for (k, item) in (others.prefix(1) + papers.prefix(2)).enumerated() {
            let p = row(line(item), list: 1) ?? CGPoint(x: 400, y: 330 + CGFloat(k) * 112)
            await glide(to: CGPoint(x: 420 - CGFloat(k) * 18, y: min(p.y, 770)), 0.7)
            await press("item-\(k)") { app.radar.selectedItem = item.id; app.radar.markSeen(item.id, in: tid) }
            await sleep(0.3)
            let table = all(root) { ($0 as? NSTableView)?.selectedRow == line(item) }.count
            mark("row-\(line(item))-\(table > 0)")
            await sleep(k == 0 ? 2.3 : 2.6)
        }
        mark("items-end")
        // 再去「加入并翻译」上停一下
        await glide(to: CGPoint(x: 776, y: 196), 0.8)
        await sleep(1.2)
        mark("end")
    }

    // MARK: 静态图

    static func stillScene() async {
        arrange()
        app.settings.showInspector = false
        app.settings.landscape = .auto
        func clock(_ h: Int) { DemoHooks.shared.clock = Calendar.current.date(bySettingHour: h, minute: 20, second: 0, of: Date()) }
        func dark(_ on: Bool) { NSApp.appearance = NSAppearance(named: on ? .darkAqua : .aqua) }
        app.homeTab = .shelf
        await sleep(2)
        await go()
        func shot(_ name: String, _ settle: Double = 2.2) async { await sleep(settle); mark("still:" + name); await sleep(0.8) }
        app.homeTab = .desk
        for (n, h) in [("dawn", 6), ("day", 11), ("dusk", 18), ("night", 22)] { clock(h); await shot("desk-" + n, 3.2) }
        app.homeTab = .shelf; await shot("shelf")
        app.grouping = .venue; await shot("shelf-venue"); app.grouping = .folder
        app.homeTab = .stars; await shot("stars", 4.5)
        dark(true); await shot("stars-dark", 3)
        app.homeTab = .shelf; await shot("shelf-dark", 3)
        app.homeTab = .desk; await shot("desk-dark", 3)
        dark(false)
        app.settings.showInspector = true
        let s = await open(attentionId, .translated)
        s.tab = .info; await shot("venue", 3)
        s.tab = .summary; await shot("summary", 3)
        s.mode = .sideBySide; app.focusReading = true; app.settings.showInspector = false; await shot("side", 4)
        dark(true); app.settings.pdfTheme = .dark; await shot("side-dark", 3)
        app.settings.pdfTheme = .original
        dark(false)
    }
}
#endif
