import Foundation

public enum AppPaths {
    public static let appName = "PaperReader"

    /// ~/Library/Application Support/PaperReader
    public static var supportDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        let url = base.appendingPathComponent(appName, isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// 应用私有工具目录（如自动下载的 tectonic）
    public static var toolsDirectory: URL {
        supportDirectory.appendingPathComponent("bin", isDirectory: true)
    }

    /// Codex 线程的工作目录（只读沙箱下运行，不会写入）
    public static var codexWorkDirectory: URL {
        let url = supportDirectory.appendingPathComponent("codex-work", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// 默认文献库位置：~/PaperReader Library
    /// （放在主目录下而不是“文稿”中：macOS 对文稿/桌面/下载等文件夹有隐私保护，
    ///   访问时会弹窗请求授权，且未正式签名的应用每次更新后都可能需要重新授权）
    public static var defaultLibraryDirectory: URL {
        URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("PaperReader Library", isDirectory: true)
    }

    /// 路径是否位于 macOS 隐私保护的文件夹中（访问时会弹出授权请求）
    public static func isPrivacyProtected(_ url: URL) -> Bool {
        let home = NSHomeDirectory()
        let p = url.standardizedFileURL.path
        let protected = ["Documents", "Desktop", "Downloads", "Library/Mobile Documents", "Pictures", "Movies", "Music"].map { home + "/" + $0 }
        return protected.contains { p == $0 || p.hasPrefix($0 + "/") } || p.hasPrefix("/Volumes/")
    }
}

public extension FileManager {
    func ensureDirectory(_ url: URL) throws {
        try createDirectory(at: url, withIntermediateDirectories: true)
    }

    func fileExists(_ url: URL) -> Bool { fileExists(atPath: url.path) }

    func isDirectory(_ url: URL) -> Bool {
        var isDir: ObjCBool = false
        return fileExists(atPath: url.path, isDirectory: &isDir) && isDir.boolValue
    }

    /// 递归列出目录下所有文件（跳过隐藏文件）
    func allFiles(under root: URL) -> [URL] {
        guard let e = enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles]) else { return [] }
        var result: [URL] = []
        for case let url as URL in e {
            if (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true { result.append(url) }
        }
        return result
    }

    func copyReplacing(_ src: URL, to dst: URL) throws {
        if fileExists(atPath: dst.path) { try removeItem(at: dst) }
        try copyItem(at: src, to: dst)
    }
}

public extension URL {
    /// 相对于某个根目录的路径
    func relativePath(from root: URL) -> String {
        let a = standardizedFileURL.resolvingSymlinksInPath().path
        let b = root.standardizedFileURL.resolvingSymlinksInPath().path
        if a.hasPrefix(b + "/") { return String(a.dropFirst(b.count + 1)) }
        return lastPathComponent
    }
}

public enum TextFile {
    /// 读取文本文件：优先 UTF-8，失败时退回 Latin-1（部分老 arXiv 源码不是 UTF-8）
    public static func read(_ url: URL) -> String? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        if let s = String(data: data, encoding: .utf8) { return s }
        if let s = String(data: data, encoding: .isoLatin1) { return s }
        return String(decoding: data, as: UTF8.self)
    }

    public static func write(_ s: String, to url: URL) throws {
        try FileManager.default.ensureDirectory(url.deletingLastPathComponent())
        try s.data(using: .utf8)!.write(to: url, options: .atomic)
    }
}
