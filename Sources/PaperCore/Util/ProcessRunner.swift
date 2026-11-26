import Foundation

public struct ProcessResult: Sendable {
    public var exitCode: Int32
    public var stdout: String
    public var stderr: String
    public var timedOut: Bool
    public var succeeded: Bool { exitCode == 0 && !timedOut }
}

public enum ProcessError: LocalizedError {
    case notFound(String)
    case launchFailed(String)

    public var errorDescription: String? {
        switch self {
        case .notFound(let s): return "找不到可执行文件：\(s)"
        case .launchFailed(let s): return "启动进程失败：\(s)"
        }
    }
}

/// 线程安全的数据收集器
final class DataCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var data = Data()
    private let limit: Int
    init(limit: Int = 8 << 20) { self.limit = limit }
    func append(_ d: Data) {
        lock.lock()
        if data.count < limit { data.append(d.prefix(limit - data.count)) }
        lock.unlock()
    }
    var value: Data { lock.lock(); defer { lock.unlock() }; return data }
}

/// 一次性完成标记（保证 continuation 只 resume 一次）
final class OnceFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false
    /// 第一次调用返回 true，之后返回 false
    func trySet() -> Bool {
        lock.lock(); defer { lock.unlock() }
        if done { return false }
        done = true
        return true
    }
    var isSet: Bool { lock.lock(); defer { lock.unlock() }; return done }
}

public enum ProcessRunner {
    /// 异步运行子进程。超时或任务取消时会终止进程。
    public static func run(
        _ executable: String,
        _ arguments: [String],
        cwd: URL? = nil,
        environment: [String: String]? = nil,
        timeout: TimeInterval = 600,
        stdinData: Data? = nil,
        captureOutput: Bool = true
    ) async throws -> ProcessResult {
        guard FileManager.default.isExecutableFile(atPath: executable) else {
            throw ProcessError.notFound(executable)
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        if let cwd { process.currentDirectoryURL = cwd }
        process.environment = environment ?? ShellEnvironment.shared.environment

        let outCollector = DataCollector()
        let errCollector = DataCollector()
        let outPipe = Pipe()
        let errPipe = Pipe()
        let group = DispatchGroup()

        if captureOutput {
            process.standardOutput = outPipe
            process.standardError = errPipe
            group.enter(); group.enter()
            outPipe.fileHandleForReading.readabilityHandler = { h in
                let d = h.availableData
                if d.isEmpty { h.readabilityHandler = nil; group.leave() } else { outCollector.append(d) }
            }
            errPipe.fileHandleForReading.readabilityHandler = { h in
                let d = h.availableData
                if d.isEmpty { h.readabilityHandler = nil; group.leave() } else { errCollector.append(d) }
            }
        } else {
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
        }

        let inPipe = Pipe()
        if stdinData != nil { process.standardInput = inPipe } else { process.standardInput = FileHandle.nullDevice }

        let timedOutFlag = OnceFlag()
        let once = OnceFlag()

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<ProcessResult, Error>) in
                process.terminationHandler = { p in
                    // 等待输出管道关闭（最多 2 秒，防止孙进程持有管道导致卡死）
                    DispatchQueue.global().async {
                        if captureOutput { _ = group.wait(timeout: .now() + 2) }
                        let r = ProcessResult(
                            exitCode: p.terminationStatus,
                            stdout: String(decoding: outCollector.value, as: UTF8.self),
                            stderr: String(decoding: errCollector.value, as: UTF8.self),
                            timedOut: timedOutFlag.isSet
                        )
                        if once.trySet() { cont.resume(returning: r) }
                    }
                }
                do {
                    try process.run()
                } catch {
                    if once.trySet() { cont.resume(throwing: ProcessError.launchFailed("\(executable): \(error.localizedDescription)")) }
                    return
                }
                // 任务在进程启动前就已取消：onCancel 那时进程还没运行，什么也没做，这里补上终止
                if Task.isCancelled { terminate(process) }
                if let stdinData {
                    DispatchQueue.global().async {
                        try? inPipe.fileHandleForWriting.write(contentsOf: stdinData)
                        try? inPipe.fileHandleForWriting.close()
                    }
                }
                if timeout > 0 {
                    DispatchQueue.global().asyncAfter(deadline: .now() + timeout) {
                        if process.isRunning {
                            _ = timedOutFlag.trySet()
                            terminate(process)
                        }
                    }
                }
            }
        } onCancel: {
            terminate(process)
        }
    }

    static func terminate(_ process: Process) {
        guard process.isRunning else { return }
        process.terminate()
        let pid = process.processIdentifier
        DispatchQueue.global().asyncAfter(deadline: .now() + 3) {
            if process.isRunning { kill(pid, SIGKILL) }
        }
    }
}
