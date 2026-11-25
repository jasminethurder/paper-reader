import Foundation

/// 为没有安装 TeX 的电脑下载 Tectonic（单文件 TeX 引擎，按需自动下载宏包）
public enum TectonicInstaller {
    public static var destination: URL { AppPaths.toolsDirectory.appendingPathComponent("tectonic") }

    public static func install(progress: (@Sendable (String) -> Void)? = nil) async throws -> URL {
        progress?("查询最新版本…")
        let api = URL(string: "https://api.github.com/repos/tectonic-typesetting/tectonic/releases?per_page=20")!
        let (data, resp) = try await HTTPClient.shared.data(from: api)
        guard resp.statusCode == 200, let releases = try JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            throw PipelineError.aborted("无法获取 Tectonic 版本信息（HTTP \(resp.statusCode)）")
        }
        #if arch(arm64)
        let archKeys = ["aarch64-apple-darwin", "arm64-apple-darwin"]
        #else
        let archKeys = ["x86_64-apple-darwin"]
        #endif
        var assetURL: URL?
        var version = ""
        outer: for r in releases {
            guard let tag = r["tag_name"] as? String, tag.hasPrefix("tectonic@"), (r["prerelease"] as? Bool) != true,
                  let assets = r["assets"] as? [[String: Any]] else { continue }
            for a in assets {
                guard let name = a["name"] as? String, name.hasSuffix(".tar.gz"), archKeys.contains(where: { name.contains($0) }),
                      let u = a["browser_download_url"] as? String, let url = URL(string: u) else { continue }
                assetURL = url
                version = tag
                break outer
            }
        }
        guard let assetURL else { throw PipelineError.aborted("没有找到适用于本机架构的 Tectonic 安装包") }
        let ver = version
        progress?("下载 \(ver)…")
        let tmpDir = AppPaths.supportDirectory.appendingPathComponent("tectonic-download", isDirectory: true)
        try? FileManager.default.removeItem(at: tmpDir)
        try FileManager.default.ensureDirectory(tmpDir)
        let archive = tmpDir.appendingPathComponent("tectonic.tar.gz")
        _ = try await HTTPClient.shared.download(from: assetURL, to: archive) { f in
            if f >= 0 { progress?("下载 \(ver)… \(Int(f * 100))%") }
        }
        progress?("解压…")
        let r = try await ProcessRunner.run("/usr/bin/tar", ["-xzf", archive.path, "-C", tmpDir.path], timeout: 120)
        guard r.succeeded else { throw PipelineError.aborted("解压失败：\(r.stderr.prefix(200))") }
        guard let bin = FileManager.default.allFiles(under: tmpDir).first(where: { $0.lastPathComponent == "tectonic" }) else {
            throw PipelineError.aborted("安装包中没有找到 tectonic")
        }
        try FileManager.default.ensureDirectory(AppPaths.toolsDirectory)
        try FileManager.default.copyReplacing(bin, to: destination)
        _ = try? await ProcessRunner.run("/bin/chmod", ["+x", destination.path], timeout: 10)
        _ = try? await ProcessRunner.run("/usr/bin/xattr", ["-d", "com.apple.quarantine", destination.path], timeout: 10)
        try? FileManager.default.removeItem(at: tmpDir)
        progress?("已安装 \(version)")
        return destination
    }
}
