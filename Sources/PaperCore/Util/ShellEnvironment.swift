import Foundation

/// 从用户的登录 shell 中获取完整环境变量（PATH、代理等）。
/// 从 Finder 启动的 GUI 程序只有极简的 PATH，无法找到通过 nvm / Homebrew 安装的 codex、TeX 等工具，
/// 也拿不到终端里配置的 HTTPS_PROXY，因此需要主动捕获。
public final class ShellEnvironment: @unchecked Sendable {
    public static let shared = ShellEnvironment()

    /// 子进程（Codex、TeX）使用的代理：继承 shell 环境 / 使用自定义代理 / 不用代理
    public enum ChildProxy: Sendable, Equatable {
        case inherit
        case custom(ProxySetting)
        case direct
    }

    private let lock = NSLock()
    /// 不含额外 PATH 与代理覆盖的基础环境
    private var _base: [String: String]
    private var _extra: [String] = []
    private var _childProxy: ChildProxy = .inherit
    /// 实际提供给子进程的环境（_base + 额外 PATH + 代理覆盖），在任何一项变化时重新计算
    private var _environment: [String: String]
    private var loaded = false
    /// 正在进行的捕获（并发调用 load() 共享同一次，避免同时启动多个登录 shell）
    private var loadingTask: Task<Void, Never>?

    /// 用户在设置中额外指定的 PATH 目录（优先级最高）
    public var extraPathEntries: [String] { lock.lock(); defer { lock.unlock() }; return _extra }

    public var environment: [String: String] {
        lock.lock(); defer { lock.unlock() }
        return _environment
    }

    /// 上次从登录 shell 捕获到的 PATH（只缓存 PATH，不缓存可能含密钥的其它变量），
    /// 启动时先用它查找 codex / TeX，不必等登录 shell 启动完
    private static var pathCacheURL: URL { AppPaths.supportDirectory.appendingPathComponent("shell-path.txt") }

    private init() {
        var env = ProcessInfo.processInfo.environment
        if let cached = try? String(contentsOf: Self.pathCacheURL, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines),
           !cached.isEmpty {
            env["PATH"] = cached
        }
        _base = env
        _environment = Self.augment(env, extra: [])
    }

    public var isLoaded: Bool { lock.lock(); defer { lock.unlock() }; return loaded }

    /// 捕获登录 shell 的环境（只执行一次，之后可用 force 重新捕获）
    public func load(force: Bool = false) async {
        guard let task = loadTask(force: force) else { return }
        await task.value
    }

    /// 返回需要等待的捕获任务；已加载且不强制时返回 nil
    private func loadTask(force: Bool) -> Task<Void, Never>? {
        lock.lock(); defer { lock.unlock() }
        if loaded && !force { return nil }
        if let t = loadingTask, !force { return t }
        let t = Task { await self.performLoad() }
        loadingTask = t
        return t
    }

    private func performLoad() async {
        let captured = await Self.captureLoginShellEnvironment()
        var env = ProcessInfo.processInfo.environment
        if let captured {
            for (k, v) in captured where !Self.ignoredKeys.contains(k) { env[k] = v }
        }
        finishLoad(env)
        if captured != nil, let path = env["PATH"] {
            try? path.write(to: Self.pathCacheURL, atomically: true, encoding: .utf8)
        }
    }

    private func finishLoad(_ env: [String: String]) {
        lock.lock(); defer { lock.unlock() }
        _base = env
        loaded = true
        loadingTask = nil
        recomputeLocked()
    }

    /// 需持有 lock
    private func recomputeLocked() {
        var env = Self.augment(_base, extra: _extra)
        let proxyKeys = ["HTTPS_PROXY", "https_proxy", "HTTP_PROXY", "http_proxy", "ALL_PROXY", "all_proxy"]
        switch _childProxy {
        case .inherit:
            break
        case .direct:
            for k in proxyKeys { env.removeValue(forKey: k) }
        case .custom(let p):
            let url = "\(p.scheme)://\(p.host):\(p.port)"
            for k in proxyKeys { env[k] = url }
            if env["NO_PROXY"] == nil && env["no_proxy"] == nil {
                env["NO_PROXY"] = "localhost,127.0.0.1,::1"
                env["no_proxy"] = "localhost,127.0.0.1,::1"
            }
        }
        _environment = env
    }

    /// 设置额外的 PATH 目录（替换之前设置的，不会残留旧目录）
    public func setExtraPath(_ entries: [String]) {
        lock.lock()
        _extra = entries
        recomputeLocked()
        lock.unlock()
    }

    /// 让 Codex、TeX 等子进程使用与下载相同的代理设置（重启 Codex 后生效）
    public func setChildProxy(_ p: ChildProxy) {
        lock.lock()
        _childProxy = p
        recomputeLocked()
        lock.unlock()
    }

    /// 在 PATH 中查找可执行文件
    public func which(_ name: String) -> String? {
        if name.hasPrefix("/") { return FileManager.default.isExecutableFile(atPath: name) ? name : nil }
        let path = environment["PATH"] ?? ""
        for dir in path.split(separator: ":") {
            let candidate = (String(dir) as NSString).appendingPathComponent(name)
            if FileManager.default.isExecutableFile(atPath: candidate) { return candidate }
        }
        return nil
    }

    // MARK: - 代理

    public struct ProxySetting: Sendable, Equatable {
        public var scheme: String   // http / socks5
        public var host: String
        public var port: Int
    }

    /// 从环境变量中解析代理（HTTPS_PROXY / HTTP_PROXY / ALL_PROXY）
    public var proxyFromEnvironment: ProxySetting? {
        // 读基础环境（不含自定义代理覆盖），否则“自动”模式会读到自己写进去的值
        lock.lock(); let env = _base; lock.unlock()
        let keys = ["HTTPS_PROXY", "https_proxy", "HTTP_PROXY", "http_proxy", "ALL_PROXY", "all_proxy"]
        for k in keys {
            if let v = env[k], let p = Self.parseProxy(v) { return p }
        }
        return nil
    }

    public static func parseProxy(_ value: String) -> ProxySetting? {
        var v = value.trimmingCharacters(in: .whitespaces)
        if v.isEmpty { return nil }
        if !v.contains("://") { v = "http://" + v }
        guard let comps = URLComponents(string: v), let host = comps.host, !host.isEmpty else { return nil }
        let scheme = (comps.scheme ?? "http").lowercased()
        let port = comps.port ?? (scheme.hasPrefix("socks") ? 1080 : 8080)
        return ProxySetting(scheme: scheme, host: host, port: port)
    }

    // MARK: - 内部实现

    private static let ignoredKeys: Set<String> = ["PWD", "OLDPWD", "SHLVL", "_", "TERM_SESSION_ID", "TMUX", "TMUX_PANE", "ZSH_EXECUTION_STRING"]

    static func augment(_ env: [String: String], extra: [String]) -> [String: String] {
        var env = env
        let home = env["HOME"] ?? NSHomeDirectory()
        var parts = (env["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin").split(separator: ":").map(String.init)
        var common = [
            "/opt/homebrew/bin", "/opt/homebrew/sbin", "/usr/local/bin",
            "/Library/TeX/texbin", "/usr/texbin",
            "\(home)/.local/bin", "\(home)/.npm-global/bin", "\(home)/.bun/bin", "\(home)/.cargo/bin",
            "\(home)/Library/TinyTeX/bin/universal-darwin", "\(home)/bin",
            "/usr/bin", "/bin", "/usr/sbin", "/sbin",
        ]
        // nvm 安装的 node 全局包
        let nvmDir = "\(home)/.nvm/versions/node"
        if let versions = try? FileManager.default.contentsOfDirectory(atPath: nvmDir) {
            for v in versions.sorted(by: >) { common.append("\(nvmDir)/\(v)/bin") }
        }
        // 应用私有工具目录（例如自动下载的 tectonic）
        common.append(AppPaths.toolsDirectory.path)
        for e in extra.reversed() where !e.isEmpty {
            parts.removeAll { $0 == e }
            parts.insert(e, at: 0)
        }
        for c in common where !parts.contains(c) { parts.append(c) }
        env["PATH"] = parts.joined(separator: ":")
        if env["LANG"] == nil || env["LANG"]?.isEmpty == true { env["LANG"] = "en_US.UTF-8" }
        if env["LC_ALL"] == nil, env["LC_CTYPE"] == nil { env["LC_CTYPE"] = "UTF-8" }
        env["HOME"] = home
        return env
    }

    /// 通过 `$SHELL -l -i -c env -0` 获取登录 shell 的环境
    static func captureLoginShellEnvironment() async -> [String: String]? {
        let shell = userShell()
        let startMarker = "__PAPER_READER_ENV_START__"
        let endMarker = "__PAPER_READER_ENV_END__"
        let command = "printf '\(startMarker)'; /usr/bin/env -0; printf '\(endMarker)'"
        for args in [["-l", "-i", "-c", command], ["-l", "-c", command]] {
            var base = ProcessInfo.processInfo.environment
            base["PAPER_READER_RESOLVING_ENV"] = "1"
            if let r = try? await ProcessRunner.run(shell, args, environment: base, timeout: 12),
               let s = Optional(r.stdout),
               let a = s.range(of: startMarker), let b = s.range(of: endMarker, options: .backwards), a.upperBound <= b.lowerBound {
                let body = s[a.upperBound..<b.lowerBound]
                var env: [String: String] = [:]
                for entry in body.split(separator: "\0") {
                    guard let eq = entry.firstIndex(of: "=") else { continue }
                    let k = String(entry[..<eq]).trimmingCharacters(in: .whitespacesAndNewlines)
                    let v = String(entry[entry.index(after: eq)...])
                    if !k.isEmpty { env[k] = v }
                }
                if env["PATH"] != nil { return env }
            }
        }
        return nil
    }

    static func userShell() -> String {
        if let pw = getpwuid(getuid()), let sh = pw.pointee.pw_shell {
            let s = String(cString: sh)
            if FileManager.default.isExecutableFile(atPath: s) { return s }
        }
        if let s = ProcessInfo.processInfo.environment["SHELL"], FileManager.default.isExecutableFile(atPath: s) { return s }
        return "/bin/zsh"
    }
}
