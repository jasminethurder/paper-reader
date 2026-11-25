import Foundation

/// 从用户的登录 shell 中获取完整环境变量（PATH、代理等）。
/// 从 Finder 启动的 GUI 程序只有极简的 PATH，无法找到通过 nvm / Homebrew 安装的 codex、TeX 等工具，
/// 也拿不到终端里配置的 HTTPS_PROXY，因此需要主动捕获。
public final class ShellEnvironment: @unchecked Sendable {
    public static let shared = ShellEnvironment()

    private let lock = NSLock()
    private var _environment: [String: String]
    private var loaded = false

    /// 用户在设置中额外指定的 PATH 目录（优先级最高）
    public var extraPathEntries: [String] = []

    public var environment: [String: String] {
        lock.lock(); defer { lock.unlock() }
        return _environment
    }

    private init() {
        _environment = ProcessInfo.processInfo.environment
        _environment = Self.augment(_environment, extra: [])
    }

    public var isLoaded: Bool { lock.lock(); defer { lock.unlock() }; return loaded }

    /// 捕获登录 shell 的环境（只执行一次，之后可调用 reload）
    public func load(force: Bool = false) async {
        if isLoaded && !force { return }
        let captured = await Self.captureLoginShellEnvironment()
        var env = ProcessInfo.processInfo.environment
        if let captured {
            for (k, v) in captured where !Self.ignoredKeys.contains(k) { env[k] = v }
        }
        env = Self.augment(env, extra: extraPathEntries)
        store(env)
    }

    private func store(_ env: [String: String]) {
        lock.lock()
        _environment = env
        loaded = true
        lock.unlock()
    }

    public func setExtraPath(_ entries: [String]) {
        extraPathEntries = entries
        lock.lock()
        _environment = Self.augment(_environment, extra: entries)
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
        let env = environment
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
