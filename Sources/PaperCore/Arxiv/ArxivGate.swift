import Foundation

/// 接口暂时拒绝访问（请求太频繁、要求人机验证等，返回 403 / 429）
public struct ArxivBlocked: LocalizedError, Equatable {
    public var until: Date
    public var site = "arXiv"
    public var errorDescription: String? { "\(site) 接口暂时拒绝访问，\(Self.clock(until)) 之后再试" }

    static func clock(_ d: Date) -> String {
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        return f.string(from: d)
    }
}

/// 所有 arXiv 接口请求都走这里。arXiv 要求同一时间只有一个连接、两次请求至少隔 3 秒；
/// 被拒后停一段时间不再请求（记在磁盘上，重启后仍有效），避免越试越久。
/// 查询出处用的 OpenAlex、Crossref、OpenReview 也各有一个闸门（见 VenueLookup）。
public actor ArxivGate {
    public typealias Fetch = @Sendable (URL) async throws -> (Data, HTTPURLResponse)

    public static let shared = ArxivGate(stateURL: AppPaths.supportDirectory.appendingPathComponent("arxiv-api.json")) {
        // 429 不在这里立刻重试：交给闸门停下来等
        try await HTTPClient.shared.data(from: $0, retryStatus: false)
    }

    private struct State: Codable { var blockedUntil: Date? }

    private let stateURL: URL?
    private let site: String
    private let gap: TimeInterval
    private let cooldown: TimeInterval
    private let fetch: Fetch
    private var last = Date.distantPast
    private var tail: Task<Void, Never>?

    init(stateURL: URL?, site: String = "arXiv", gap: TimeInterval = 3.2, cooldown: TimeInterval = 1800, fetch: @escaping Fetch) {
        self.stateURL = stateURL
        self.site = site
        self.gap = gap
        self.cooldown = cooldown
        self.fetch = fetch
    }

    /// 每次都读文件：同时开着的其他进程（prtool、另一个窗口）被拒时也一起停
    public var blockedUntil: Date? {
        guard let stateURL, let d = try? Data(contentsOf: stateURL), let until = (try? JSONDecoder().decode(State.self, from: d))?.blockedUntil,
              until > Date() else { return nil }
        return until
    }

    private func setBlocked(_ until: Date?) {
        guard let stateURL else { return }
        try? JSONEncoder().encode(State(blockedUntil: until)).write(to: stateURL, options: .atomic)
    }

    public func data(from url: URL) async throws -> Data {
        let previous = tail
        let work = Task { () throws -> Data in
            await previous?.value
            try Task.checkCancellation()
            return try await self.perform(url)
        }
        tail = Task { _ = await work.result }
        return try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
    }

    private func perform(_ url: URL) async throws -> Data {
        if let until = blockedUntil { throw ArxivBlocked(until: until, site: site) }
        let wait = gap - Date().timeIntervalSince(last)
        if wait > 0 { try await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000)) }
        defer { last = Date() }
        let (data, resp) = try await fetch(url)
        switch resp.statusCode {
        case 200..<300:
            return data
        case 403, 429:
            let asked = resp.value(forHTTPHeaderField: "Retry-After").flatMap { Double($0.trimmingCharacters(in: .whitespaces)) } ?? 0
            let until = Date().addingTimeInterval(min(86400, max(cooldown, asked)))
            setBlocked(until)
            throw ArxivBlocked(until: until, site: site)
        default:
            throw HTTPError.status(resp.statusCode, url)
        }
    }
}
