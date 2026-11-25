import Foundation

/// 网络代理模式
public enum ProxyMode: String, Codable, CaseIterable, Sendable {
    case automatic   // 若终端环境变量中有 HTTPS_PROXY 则使用，否则跟随系统
    case system      // 跟随系统代理设置
    case custom      // 使用自定义地址
    case direct      // 不使用代理
}

public final class HTTPClient: @unchecked Sendable {
    public static let shared = HTTPClient()

    private let lock = NSLock()
    private var _session: URLSession
    private var mode: ProxyMode = .automatic
    private var customProxy: String = ""

    public static let userAgent = "PaperReader/1.0 (macOS; academic reading tool)"

    private init() {
        _session = Self.makeSession(proxy: nil, direct: false)
    }

    public var session: URLSession { lock.lock(); defer { lock.unlock() }; return _session }

    /// 根据代理设置重建 URLSession
    public func configure(mode: ProxyMode, custom: String) {
        var proxy: ShellEnvironment.ProxySetting? = nil
        var direct = false
        switch mode {
        case .automatic: proxy = ShellEnvironment.shared.proxyFromEnvironment
        case .system: proxy = nil
        case .custom: proxy = ShellEnvironment.parseProxy(custom)
        case .direct: direct = true
        }
        let s = Self.makeSession(proxy: proxy, direct: direct)
        lock.lock()
        self.mode = mode
        self.customProxy = custom
        let old = _session
        _session = s
        lock.unlock()
        old.finishTasksAndInvalidate()
    }

    /// 当前生效的代理描述（用于设置页展示）
    public var effectiveProxyDescription: String {
        lock.lock(); let mode = self.mode; let custom = self.customProxy; lock.unlock()
        switch mode {
        case .automatic:
            if let p = ShellEnvironment.shared.proxyFromEnvironment { return "\(p.scheme)://\(p.host):\(p.port)（来自终端环境变量）" }
            return "跟随系统设置"
        case .system: return "跟随系统设置"
        case .custom: return ShellEnvironment.parseProxy(custom).map { "\($0.scheme)://\($0.host):\($0.port)" } ?? "（地址无效）"
        case .direct: return "直连"
        }
    }

    static func makeSession(proxy: ShellEnvironment.ProxySetting?, direct: Bool) -> URLSession {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 60
        config.timeoutIntervalForResource = 600
        config.httpAdditionalHeaders = ["User-Agent": userAgent]
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        if direct {
            config.connectionProxyDictionary = [:]
        } else if let p = proxy {
            var dict: [AnyHashable: Any] = [:]
            if p.scheme.hasPrefix("socks") {
                dict[kCFNetworkProxiesSOCKSEnable as String] = 1
                dict[kCFNetworkProxiesSOCKSProxy as String] = p.host
                dict[kCFNetworkProxiesSOCKSPort as String] = p.port
            } else {
                dict[kCFNetworkProxiesHTTPEnable as String] = 1
                dict[kCFNetworkProxiesHTTPProxy as String] = p.host
                dict[kCFNetworkProxiesHTTPPort as String] = p.port
                dict[kCFNetworkProxiesHTTPSEnable as String] = 1
                dict[kCFNetworkProxiesHTTPSProxy as String] = p.host
                dict[kCFNetworkProxiesHTTPSPort as String] = p.port
            }
            dict[kCFNetworkProxiesExceptionsList as String] = ["localhost", "127.0.0.1", "::1"]
            config.connectionProxyDictionary = dict
        }
        return URLSession(configuration: config)
    }

    public func data(from url: URL) async throws -> (Data, HTTPURLResponse) {
        var req = URLRequest(url: url)
        req.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        let (data, resp) = try await session.data(for: req)
        guard let http = resp as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        return (data, http)
    }

    /// 下载文件到指定位置，带进度回调（0...1，未知总长时为 -1）
    public func download(from url: URL, to destination: URL, progress: (@Sendable (Double) -> Void)? = nil) async throws -> HTTPURLResponse {
        var req = URLRequest(url: url)
        req.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        let delegate = DownloadProgressDelegate(progress: progress)
        let (tmp, resp) = try await session.download(for: req, delegate: delegate)
        guard let http = resp as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        guard (200..<300).contains(http.statusCode) else {
            try? FileManager.default.removeItem(at: tmp)
            throw HTTPError.status(http.statusCode, url)
        }
        try FileManager.default.ensureDirectory(destination.deletingLastPathComponent())
        if FileManager.default.fileExists(atPath: destination.path) { try FileManager.default.removeItem(at: destination) }
        try FileManager.default.moveItem(at: tmp, to: destination)
        return http
    }
}

public enum HTTPError: LocalizedError {
    case status(Int, URL)
    public var errorDescription: String? {
        switch self {
        case .status(let code, let url): return "请求失败（HTTP \(code)）：\(url.absoluteString)"
        }
    }
}

final class DownloadProgressDelegate: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    let progress: (@Sendable (Double) -> Void)?
    private var lastReport = Date.distantPast
    init(progress: (@Sendable (Double) -> Void)?) { self.progress = progress }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        guard let progress else { return }
        let now = Date()
        if now.timeIntervalSince(lastReport) < 0.1 { return }
        lastReport = now
        if totalBytesExpectedToWrite > 0 {
            progress(Double(totalBytesWritten) / Double(totalBytesExpectedToWrite))
        } else {
            progress(-1)
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        // async API 会自行处理文件
    }
}
