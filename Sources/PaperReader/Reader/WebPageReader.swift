import SwiftUI
import WebKit
import Network
import PaperCore

/// 网页导入论文的“网页 / 网页翻译”模式：在 app 内打开原网站。
/// 两种模式共用一个 WebView：切换时不重新加载，只切换是否显示插入的译文。
@Observable
@MainActor
final class LivePageController: NSObject, WKNavigationDelegate, WKUIDelegate, WKScriptMessageHandler {
    let url: URL
    @ObservationIgnored let webView: BridgedWebView
    var progress: Double = 0
    var isLoading = false
    var failure: String?
    /// 插入到网页中的译文段数（nil 表示还没插入）
    var injected: Int?
    @ObservationIgnored private var observations: [NSKeyValueObservation] = []
    @ObservationIgnored private var pairs: [[String]] = []
    @ObservationIgnored private var showTranslation = false
    @ObservationIgnored private var chineseOnly = false
    @ObservationIgnored private var pageReady = false
    /// 页面加载完成后滚动到上次的位置（0...1）
    @ObservationIgnored var restoreFraction: Double?
    @ObservationIgnored private static let injectScript: String =
        (try? String(contentsOf: WebResources.directory.appendingPathComponent("inject.js"), encoding: .utf8)) ?? ""

    init(url: URL, proxy: ShellEnvironment.ProxySetting?) {
        self.url = url
        let config = WKWebViewConfiguration()
        let store = WKWebsiteDataStore.default()
        if let proxy, let port = NWEndpoint.Port(rawValue: UInt16(clamping: proxy.port)) {
            // 与下载、Codex 使用同一个代理设置
            let endpoint = NWEndpoint.hostPort(host: NWEndpoint.Host(proxy.host), port: port)
            store.proxyConfigurations = [proxy.scheme.hasPrefix("socks") ? ProxyConfiguration(socksv5Proxy: endpoint)
                                                                         : ProxyConfiguration(httpCONNECTProxy: endpoint)]
        } else {
            store.proxyConfigurations = []   // 跟随系统设置
        }
        config.websiteDataStore = store
        // 网页自己静音自动播放的演示视频照常播放；有声音的需要点一下
        config.mediaTypesRequiringUserActionForPlayback = .audio
        config.userContentController.addUserScript(WKUserScript(source: Self.injectScript, injectionTime: .atDocumentEnd, forMainFrameOnly: true))
        // 一开始就给一个正常的窗口尺寸：尺寸为 0 时网页会先按手机版排版，之后变宽时阅读位置会跑到页面中间
        webView = BridgedWebView(frame: CGRect(x: 0, y: 0, width: 1000, height: 800), configuration: config)
        super.init()
        webView.navigationDelegate = self
        webView.uiDelegate = self
        config.userContentController.add(WeakScriptHandler(self), name: "prReady")
        webView.allowsMagnification = true
        webView.allowsBackForwardNavigationGestures = false
        observations = [
            webView.observe(\.estimatedProgress, options: [.new]) { [weak self] wv, _ in
                let p = wv.estimatedProgress
                Task { @MainActor in self?.progress = p }
            },
            webView.observe(\.isLoading, options: [.new]) { [weak self] wv, _ in
                let loading = wv.isLoading
                Task { @MainActor in self?.isLoading = loading }
            },
        ]
        load()
    }

    func load() {
        failure = nil
        pageReady = false
        injected = nil
        webView.load(URLRequest(url: url))
    }

    /// 更新译文（[[原文, 译文]]）；页面已加载时立即插入
    func setTranslations(_ pairs: [[String]]) {
        self.pairs = pairs
        if pageReady { inject() }
    }

    func setMode(showTranslation: Bool, chineseOnly: Bool) {
        self.showTranslation = showTranslation
        self.chineseOnly = chineseOnly
        guard pageReady else { return }
        webView.evaluateJavaScript("window.__prSetMode && __prSetMode(\(showTranslation), \(chineseOnly))", completionHandler: nil)
        if showTranslation && injected == nil && !pairs.isEmpty { inject() }
    }

    private func inject() {
        guard let data = try? JSONSerialization.data(withJSONObject: pairs), let json = String(data: data, encoding: .utf8) else { return }
        let js = "(function(){ if (!window.__prApply) return -1; const n = __prApply(\(json)); __prSetMode(\(showTranslation), \(chineseOnly)); return n; })()"
        webView.evaluateJavaScript(js) { [weak self] result, _ in
            let n = (result as? Int) ?? (result as? NSNumber)?.intValue
            MainActor.assumeIsolated { if let n, n >= 0 { self?.injected = n } }
        }
    }

    /// 当前滚动位置（0...1），离开时保存
    func scrollFraction() async -> Double? {
        await withCheckedContinuation { c in
            webView.evaluateJavaScript("window.__prScrollFraction ? __prScrollFraction() : null") { r, _ in
                c.resume(returning: (r as? NSNumber)?.doubleValue)
            }
        }
    }

    func zoom(_ delta: CGFloat) {
        webView.pageZoom = min(2.5, max(0.5, (webView.pageZoom + delta) * 100).rounded() / 100)
    }

    // MARK: 导航

    /// 网页的 DOM 解析完成（由注入脚本通知）：马上插入译文、回到上次的位置
    nonisolated func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        MainActor.assumeIsolated {
            pageReady = true
            failure = nil
            if !pairs.isEmpty { inject() } else {
                webView.evaluateJavaScript("window.__prSetMode && __prSetMode(\(showTranslation), \(chineseOnly))", completionHandler: nil)
            }
            if let f = restoreFraction, f > 0.001 {
                webView.evaluateJavaScript("window.__prScrollTo && __prScrollTo(\(f))", completionHandler: nil)
            }
        }
    }

    nonisolated func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        MainActor.assumeIsolated {
            failure = nil
            if !pageReady {
                pageReady = true
                if !pairs.isEmpty { inject() }
            }
            // 图片、图表加载完后页面变长了：再校正一次上次的阅读位置
            if let f = restoreFraction, f > 0.001 {
                restoreFraction = nil
                webView.evaluateJavaScript("window.__prScrollTo && __prScrollTo(\(f))", completionHandler: nil)
            }
            // 有些网页的正文是加载完成后再由脚本补上的：稍后再插一次译文
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, !self.pairs.isEmpty, (self.injected ?? 0) < self.pairs.count / 2 else { return }
                    self.inject()
                }
            }
        }
    }

    nonisolated func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        MainActor.assumeIsolated { fail(error) }
    }

    nonisolated func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        MainActor.assumeIsolated { fail(error) }
    }

    private func fail(_ error: Error) {
        let ns = error as NSError
        if ns.domain == NSURLErrorDomain && ns.code == NSURLErrorCancelled { return }
        failure = error.localizedDescription
    }

    /// 页面内的锚点跳转照常进行；点到其它网址的链接用默认浏览器打开
    nonisolated func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                             decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
        MainActor.assumeIsolated {
            guard navigationAction.navigationType == .linkActivated, navigationAction.targetFrame?.isMainFrame ?? true,
                  let target = navigationAction.request.url else { return decisionHandler(.allow) }
            if Self.sameDocument(target, webView.url ?? url) { return decisionHandler(.allow) }
            if ["http", "https", "mailto"].contains(target.scheme?.lowercased() ?? "") { NSWorkspace.shared.open(target) }
            decisionHandler(.cancel)
        }
    }

    /// target="_blank" / window.open：在默认浏览器中打开
    nonisolated func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                             for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        MainActor.assumeIsolated {
            if let u = navigationAction.request.url, ["http", "https"].contains(u.scheme?.lowercased() ?? "") { NSWorkspace.shared.open(u) }
        }
        return nil
    }

    static func sameDocument(_ a: URL, _ b: URL) -> Bool {
        var x = URLComponents(url: a, resolvingAgainstBaseURL: false), y = URLComponents(url: b, resolvingAgainstBaseURL: false)
        x?.fragment = nil
        y?.fragment = nil
        return x?.url == y?.url
    }
}

/// 在 SwiftUI 中显示一个现成的 WKWebView
struct LiveWebViewHost: NSViewRepresentable {
    let view: WKWebView
    func makeNSView(context: Context) -> WKWebView { view }
    func updateNSView(_ nsView: WKWebView, context: Context) {}
}

/// “网页 / 网页翻译”阅读区
struct WebPageReader: View {
    @Environment(AppModel.self) private var model
    let paperId: String
    let page: LivePageController
    /// 是否显示译文（“网页翻译”模式）
    let translated: Bool
    var onTranslate: (String) -> Void
    var onAsk: (String) -> Void
    @AppStorage("webReader.chineseOnly") private var chineseOnly = false
    @State private var pairCount = 0

    var body: some View {
        VStack(spacing: 0) {
            bar
            Divider()
            ZStack(alignment: .top) {
                LiveWebViewHost(view: page.webView)
                if page.isLoading && page.progress < 1 {
                    ProgressView(value: max(0.05, page.progress))
                        .progressViewStyle(.linear)
                        .controlSize(.mini)
                        .tint(Palette.accent)
                }
                if let f = page.failure { failureCard(f) }
            }
        }
        .onAppear {
            page.webView.extraMenuItems = { text in
                [ClosureMenuItem(title: "翻译", symbol: "character.bubble") { onTranslate(text) },
                 ClosureMenuItem(title: "问 Codex…", symbol: "bubble.left.and.text.bubble.right") { onAsk(text) },
                 ClosureMenuItem(title: "复制", symbol: "doc.on.doc") { copyToPasteboard(text) }]
            }
            loadTranslations()
            page.setMode(showTranslation: translated, chineseOnly: chineseOnly)
        }
        .onChange(of: translated) { page.setMode(showTranslation: translated, chineseOnly: chineseOnly) }
        .onChange(of: chineseOnly) { page.setMode(showTranslation: translated, chineseOnly: chineseOnly) }
        .onReceive(NotificationCenter.default.publisher(for: .paperFilesChanged)) { n in
            if (n.object as? String) == paperId { loadTranslations() }
        }
    }

    var bar: some View {
        HStack(spacing: 10) {
            if translated {
                Picker("", selection: $chineseOnly) {
                    Text("中英对照").tag(false)
                    Text("仅中文").tag(true)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 150)
                Text(status).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                if pairCount == 0 {
                    translateButton
                }
            } else {
                Image(systemName: "globe").foregroundStyle(.secondary)
                Text(page.url.host ?? page.url.absoluteString).font(.system(size: 11.5)).foregroundStyle(.secondary).lineLimit(1)
                Text("在 app 内打开原网页，交互图表、视频都能直接用").font(.system(size: 11)).foregroundStyle(.tertiary).lineLimit(1)
            }
            Spacer()
            Button { page.zoom(-0.1) } label: { Image(systemName: "textformat.size.smaller") }.help("缩小")
            Button { page.zoom(0.1) } label: { Image(systemName: "textformat.size.larger") }.help("放大")
            Button { page.load() } label: { Image(systemName: "arrow.clockwise") }.help("重新加载")
            Button { NSWorkspace.shared.open(page.url) } label: { Image(systemName: "safari") }.help("在浏览器中打开")
        }
        .buttonStyle(.borderless)
        .controlSize(.small)
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(Palette.bar)
    }

    var status: String {
        if let job = model.job(paperId, .translate) {
            return "正在翻译 \(job.progress >= 0 ? "\(Int(job.progress * 100))%" : "…")，完成后会自动显示"
        }
        if pairCount == 0 { return "还没有译文" }
        guard let n = page.injected else { return page.isLoading ? "网页加载中…" : "正在插入译文…" }
        if n == 0 { return "网页内容和翻译时不一致，没有对上的段落；可以用「双语」模式阅读译文" }
        return "已显示 \(n) 段译文"
    }

    @ViewBuilder
    var translateButton: some View {
        if model.job(paperId, .translate) == nil {
            Button("翻译") { model.translate(paperId) }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
        }
    }

    func failureCard(_ message: String) -> some View {
        VStack(spacing: 12) {
            Image(systemName: "wifi.exclamationmark").font(.system(size: 34, weight: .light)).foregroundStyle(.orange)
            Text("网页无法加载").font(.title3.weight(.semibold))
            Text(message).font(.system(size: 12)).foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 420)
            Text("网页模式需要联网。离线时可以切换到「原文」「中文」或「双语」，阅读导入时保存的版本。")
                .font(.system(size: 11.5)).foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 420)
            Button("重新加载") { page.load() }.buttonStyle(.borderedProminent)
        }
        .padding(30)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Palette.pane)
    }

    /// 从分段文件读出已翻译的段落
    func loadTranslations() {
        let url = model.files(paperId).segments
        Task.detached(priority: .userInitiated) {
            var pairs: [[String]] = []
            if let data = try? Data(contentsOf: url), let doc = try? JSONDecoder().decode(SegmentedDocument.self, from: data) {
                for u in doc.units where u.state == .done {
                    if let t = u.translation, !t.isEmpty { pairs.append([u.source, t]) }
                }
            }
            let result = pairs
            await MainActor.run {
                pairCount = result.count
                page.setTranslations(result)
            }
        }
    }
}

/// 每篇论文一个网页控制器（切换阅读模式时复用，不重新加载）
@MainActor
final class LivePageHolder {
    private var controller: LivePageController?

    func controller(for url: URL, proxy: ShellEnvironment.ProxySetting?, restore: Double?) -> LivePageController {
        if let c = controller, c.url == url { return c }
        let c = LivePageController(url: url, proxy: proxy)
        c.restoreFraction = restore
        controller = c
        return c
    }

    var current: LivePageController? { controller }
}
