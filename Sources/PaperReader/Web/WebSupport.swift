import SwiftUI
import WebKit
import PDFKit
import UniformTypeIdentifiers

/// 网页资源目录：打包后位于 .app/Contents/Resources/web；开发时使用源码目录下的 Resources/web
enum WebResources {
    static let directory: URL = {
        if let r = Bundle.main.resourceURL?.appendingPathComponent("web"), FileManager.default.fileExists(atPath: r.appendingPathComponent("common.css").path) {
            return r
        }
        #if DEBUG
        // 开发模式：Sources/PaperReader/Web/WebSupport.swift → 项目根目录
        let src = URL(fileURLWithPath: #filePath)
        let root = src.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        return root.appendingPathComponent("Resources/web")
        #else
        // 发布版不带源码路径（#filePath 会把编译机器上的绝对路径写进程序）
        return Bundle.main.bundleURL.appendingPathComponent("Contents/Resources/web")
        #endif
    }()
}

/// pr://app/<path> → 应用内网页资源；pr://file/<绝对路径> → 本地文件（PDF 图片可加 ?img=1 转为 PNG）
final class PRSchemeHandler: NSObject, WKURLSchemeHandler {
    static let shared = PRSchemeHandler()
    private let cache = NSCache<NSString, NSData>()

    func webView(_ webView: WKWebView, start task: WKURLSchemeTask) {
        guard let url = task.request.url else { return }
        let host = url.host ?? ""
        var data: Data?
        var mime = "application/octet-stream"
        let path = url.path.removingPercentEncoding ?? url.path
        if host == "app" {
            let file = WebResources.directory.appendingPathComponent(String(path.drop(while: { $0 == "/" })))
            if file.standardizedFileURL.path.hasPrefix(WebResources.directory.standardizedFileURL.path) {
                data = try? Data(contentsOf: file)
                mime = Self.mimeType(file.pathExtension)
            }
        } else if host == "file" {
            let file = URL(fileURLWithPath: path)
            let wantsImage = url.query?.contains("img=1") == true
            let key = (file.path + (wantsImage ? "#img" : "")) as NSString
            if let cached = cache.object(forKey: key) {
                data = cached as Data
                mime = wantsImage ? "image/png" : Self.mimeType(file.pathExtension)
            } else if wantsImage {
                data = Self.renderPDFImage(file)
                mime = "image/png"
                if let data { cache.setObject(data as NSData, forKey: key) }
            } else {
                data = try? Data(contentsOf: file)
                mime = Self.mimeType(file.pathExtension)
            }
        }
        guard let data else {
            task.didFailWithError(URLError(.fileDoesNotExist))
            return
        }
        let resp = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: [
            "Content-Type": mime, "Content-Length": "\(data.count)", "Cache-Control": "max-age=3600",
        ])!
        task.didReceive(resp)
        task.didReceive(data)
        task.didFinish()
    }

    func webView(_ webView: WKWebView, stop task: WKURLSchemeTask) {}

    static func mimeType(_ ext: String) -> String {
        switch ext.lowercased() {
        case "html": return "text/html; charset=utf-8"
        case "css": return "text/css; charset=utf-8"
        case "js": return "text/javascript; charset=utf-8"
        case "json": return "application/json"
        case "woff2": return "font/woff2"
        case "woff": return "font/woff"
        case "ttf": return "font/ttf"
        case "png": return "image/png"
        case "jpg", "jpeg": return "image/jpeg"
        case "gif": return "image/gif"
        case "svg": return "image/svg+xml"
        case "pdf": return "application/pdf"
        default: return UTType(filenameExtension: ext)?.preferredMIMEType ?? "application/octet-stream"
        }
    }

    /// 把 PDF / EPS 图片的第一页渲染成 PNG（2 倍分辨率）
    static func renderPDFImage(_ url: URL) -> Data? {
        if url.pathExtension.lowercased() == "eps" {
            guard let img = NSImage(contentsOf: url), let tiff = img.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff) else { return nil }
            return rep.representation(using: .png, properties: [:])
        }
        guard let doc = PDFDocument(url: url), let page = doc.page(at: 0) else { return nil }
        let box = page.bounds(for: .cropBox)
        let maxSide: CGFloat = 1800
        let scale = min(3, maxSide / max(box.width, box.height, 1))
        let size = CGSize(width: max(1, box.width * scale), height: max(1, box.height * scale))
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width), pixelsHigh: Int(size.height), bitsPerSample: 8,
                                         samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
              let ctx = NSGraphicsContext(bitmapImageRep: rep) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = ctx
        let cg = ctx.cgContext
        cg.setFillColor(NSColor.white.cgColor)
        cg.fill(CGRect(origin: .zero, size: size))
        cg.scaleBy(x: scale, y: scale)
        cg.translateBy(x: -box.origin.x, y: -box.origin.y)
        page.draw(with: .cropBox, to: cg)
        NSGraphicsContext.restoreGraphicsState()
        return rep.representation(using: .png, properties: [:])
    }
}

/// 支持向原生发送消息的 WebView
final class BridgedWebView: WKWebView {
    var extraMenuItems: ((String) -> [NSMenuItem])?

    // 拖入的文件交给窗口处理（导入论文），网页本身不打开它
    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { [] }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool { false }

    override func willOpenMenu(_ menu: NSMenu, with event: NSEvent) {
        super.willOpenMenu(menu, with: event)
        // 去掉“重新载入”等无用项
        menu.items.removeAll { $0.identifier?.rawValue == "WKMenuItemIdentifierReload" }
        guard let extra = extraMenuItems else { return }
        evaluateJavaScript("String(window.getSelection() || '')") { [weak menu] r, _ in
            guard let menu, let text = r as? String, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
            let items = extra(text)
            guard !items.isEmpty else { return }
            menu.insertItem(.separator(), at: 0)
            for (k, it) in items.enumerated() { menu.insertItem(it, at: k) }
        }
    }
}

/// 通用网页视图控制器：页面就绪前的 JS 调用会被排队
@MainActor
final class WebController: NSObject, WKScriptMessageHandler, WKNavigationDelegate {
    let webView: BridgedWebView
    private(set) var ready = false
    private var queue: [String] = []
    var onMessage: (([String: Any]) -> Void)?
    var onReady: (() -> Void)?

    init(page: String, transparent: Bool = true) {
        let config = WKWebViewConfiguration()
        config.setURLSchemeHandler(PRSchemeHandler.shared, forURLScheme: "pr")
        config.suppressesIncrementalRendering = false
        let ucc = WKUserContentController()
        config.userContentController = ucc
        webView = BridgedWebView(frame: .zero, configuration: config)
        webView.unregisterDraggedTypes()
        super.init()
        ucc.add(WeakScriptHandler(self), name: "bridge")
        // 网页内容跟着界面风格换颜色（common.css 里的 data-look）
        ucc.addUserScript(WKUserScript(source: Self.lookScript, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        NotificationCenter.default.addObserver(self, selector: #selector(lookChanged), name: .lookChanged, object: nil)
        webView.navigationDelegate = self
        if transparent { webView.setValue(false, forKey: "drawsBackground") }
        webView.allowsMagnification = true
        webView.load(URLRequest(url: URL(string: "pr://app/\(page)")!))
    }

    private static var lookScript: String { "document.documentElement.dataset.look = '\(Look.current.rawValue)'" }
    @objc private func lookChanged() { call(Self.lookScript) }

    func call(_ js: String) {
        if ready { webView.evaluateJavaScript(js, completionHandler: nil) } else { queue.append(js) }
    }

    /// 调用 JS 函数，参数会被 JSON 编码
    func invoke(_ fn: String, _ args: Any...) {
        let encoded = args.map { a -> String in
            if let s = a as? String { return Self.jsonString(s) }
            if let d = try? JSONSerialization.data(withJSONObject: a, options: [.fragmentsAllowed]) { return String(decoding: d, as: UTF8.self) }
            return "null"
        }
        call("\(fn)(\(encoded.joined(separator: ",")))")
    }

    /// 直接传入已编码的 JSON 数据
    func invokeRaw(_ fn: String, json: String, _ extra: String? = nil) {
        call("\(fn)(\(json)\(extra.map { "," + $0 } ?? ""))")
    }

    static func jsonString(_ s: String) -> String {
        let d = try? JSONSerialization.data(withJSONObject: [s], options: [])
        let arr = d.map { String(decoding: $0, as: UTF8.self) } ?? "[\"\"]"
        return String(arr.dropFirst().dropLast())
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let body = message.body as? [String: Any] else { return }
        if body["action"] as? String == "ready" {
            ready = true
            let q = queue
            queue = []
            for js in q { webView.evaluateJavaScript(js, completionHandler: nil) }
            onReady?()
            return
        }
        if body["action"] as? String == "open", let s = body["url"] as? String, let u = URL(string: s), ["http", "https", "mailto"].contains(u.scheme ?? "") {
            NSWorkspace.shared.open(u)
            return
        }
        onMessage?(body)
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction, decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
        if let u = navigationAction.request.url, u.scheme == "pr" {
            decisionHandler(.allow)
        } else {
            if let u = navigationAction.request.url, navigationAction.navigationType == .linkActivated { NSWorkspace.shared.open(u) }
            decisionHandler(navigationAction.navigationType == .other ? .allow : .cancel)
        }
    }
}

/// 避免 WKUserContentController 强引用导致的循环
final class WeakScriptHandler: NSObject, WKScriptMessageHandler {
    weak var target: WKScriptMessageHandler?
    init(_ t: WKScriptMessageHandler) { target = t }
    func userContentController(_ c: WKUserContentController, didReceive m: WKScriptMessage) { target?.userContentController(c, didReceive: m) }
}

/// 在 SwiftUI 中嵌入 WebController 的视图
struct WebHost: NSViewRepresentable {
    let controller: WebController
    func makeNSView(context: Context) -> WKWebView { controller.webView }
    func updateNSView(_ nsView: WKWebView, context: Context) {}
}

/// 延迟创建 WebController（@State 的初始值在每次视图初始化时都会求值，避免反复创建 WKWebView）
@MainActor
final class LazyWeb {
    private var _controller: WebController?
    let page: String
    init(page: String) { self.page = page }
    var controller: WebController {
        if let c = _controller { return c }
        let c = WebController(page: page)
        _controller = c
        return c
    }
}

// MARK: - Markdown 视图

struct MarkdownWebView: View {
    var markdown: String
    var streaming: Bool = false
    var fontSize: Double = 14
    /// 网页发来的其他消息（例如笔记里点击页码链接）
    var onMessage: (([String: Any]) -> Void)? = nil
    @State private var web = LazyWeb(page: "markdown.html")
    private var controller: WebController { web.controller }

    var body: some View {
        WebHost(controller: controller)
            .onAppear {
                if let onMessage { controller.onMessage = onMessage }
                push()
            }
            .onChange(of: markdown) { push() }
            .onChange(of: streaming) { push() }
            .onChange(of: fontSize) { controller.invoke("setFontSize", fontSize) }
    }

    private func push() {
        controller.invoke("setFontSize", fontSize)
        controller.invoke("setMarkdown", markdown, streaming)
    }
}
