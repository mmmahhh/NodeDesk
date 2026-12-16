import Foundation

/// 第三方全量管理记录索引 nsrule.bulo.top（用户 2026-12-16 决定接入）。
/// 只在用户点开「管理记录」时请求；只发 uid / mode / page / per_page，独立 ephemeral 会话：不带 cookie、不缓存、拒绝跳转。
/// 返回的数据当不可信输入：限大小、限条数、截断字段、校验编号。
final class RulingIndexClient: Sendable {
    enum Mode: String, Sendable, CaseIterable {
        case exact, related
    }

    struct Page: Sendable, Equatable {
        var records: [RulingRecord]
        var exactCount: Int
        var relatedCount: Int
        var totalPages: Int
        /// 索引里的总条数和同步进度（服务没给就是 nil）
        var indexTotal: Int?
        var indexComplete: Bool
        var coveragePct: Int
    }

    struct Failure: Error, Equatable, LocalizedError {
        let message: String
        var isRateLimited = false
        /// 429 的 Retry-After（秒），没给就是 nil
        var retryAfter: TimeInterval?
        var errorDescription: String? { message }
    }

    static let endpoint = URL(string: "https://nsrule.bulo.top/api/ruling")!
    static let perPage = 20
    static let maxPages = 1000
    static let maxBytes = 1_000_000
    static let maxCount = 10_000_000

    private let session: URLSession

    init(configuration: URLSessionConfiguration = .ephemeral) {
        let config = configuration
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.httpCookieAcceptPolicy = .never
        config.urlCache = nil
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 30
        session = URLSession(configuration: config, delegate: NoRedirect(), delegateQueue: nil)
    }

    /// uid ≤ 0 或页码越界返回 nil（不发请求）
    static func url(uid: Int, mode: Mode, page: Int) -> URL? {
        guard uid > 0, (1...maxPages).contains(page) else { return nil }
        var comps = URLComponents(url: endpoint, resolvingAgainstBaseURL: false)!
        comps.queryItems = [.init(name: "uid", value: String(uid)), .init(name: "mode", value: mode.rawValue),
                            .init(name: "page", value: String(page)), .init(name: "per_page", value: String(perPage))]
        return comps.url
    }

    func query(uid: Int, mode: Mode, page: Int) async throws -> Page {
        guard let url = Self.url(uid: uid, mode: mode, page: page) else { throw SiteError.badPath }
        var request = URLRequest(url: url)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpShouldHandleCookies = false
        var data = Data()
        let response: URLResponse
        do {
            let (bytes, r) = try await session.bytes(for: request)
            response = r
            // 边读边数，超过上限立即停（不等整包下载完）
            if r.expectedContentLength > Self.maxBytes { throw Failure(message: Self.tooLarge) }
            for try await byte in bytes {
                data.append(byte)
                if data.count > Self.maxBytes { throw Failure(message: Self.tooLarge) }
            }
        } catch let failure as Failure {
            throw failure
        } catch {
            if error is CancellationError || (error as? URLError)?.code == .cancelled { throw CancellationError() }
            throw Failure(message: "暂时连不上管理记录服务")
        }
        let http = response as? HTTPURLResponse
        let retryAfter = http?.value(forHTTPHeaderField: "Retry-After").flatMap(TimeInterval.init).flatMap { $0.isFinite ? $0 : nil }
        return try await Self.decode(data, status: http?.statusCode ?? 0, retryAfter: retryAfter)
    }

    static let tooLarge = "管理记录服务返回的内容过大"

    /// 解析复用 SiteClient 的记录解析（主线程隔离）
    @MainActor
    static func decode(_ data: Data, status: Int, retryAfter: TimeInterval? = nil) throws -> Page {
        if status == 429 { throw Failure(message: "查询过于频繁，请稍后再试", isRateLimited: true, retryAfter: retryAfter) }
        guard (200..<300).contains(status) else { throw Failure(message: "管理记录服务响应异常（HTTP \(status)）") }
        guard data.count <= maxBytes else { throw Failure(message: tooLarge) }
        guard let o = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            throw Failure(message: "管理记录服务返回格式异常")
        }
        guard o["success"] as? Bool == true else {
            let message = (o["message"] as? String).map { String($0.prefix(100)) }
            throw Failure(message: message.flatMap { $0.isEmpty ? nil : $0 } ?? "查询管理记录失败")
        }
        // data 缺失、类型不对，或有数据却一条都解析不出：都是格式变了，不能当「没有记录」
        guard let all = o["data"] as? [Any] else { throw Failure(message: "管理记录服务返回格式异常") }
        let rows = Array(all.prefix(perPage))
        let records = SiteClient.parseRulingRecords(rows)
        if !rows.isEmpty && records.isEmpty { throw Failure(message: "管理记录服务返回格式异常") }
        func count(_ key: String, in d: [String: Any]) -> Int { min(max(0, SiteClient.looseInt(d[key]) ?? 0), maxCount) }
        let index = o["index"] as? [String: Any]
        return Page(records: records,
                    exactCount: count("exactCount", in: o),
                    relatedCount: count("relatedCount", in: o),
                    totalPages: min(max(1, SiteClient.looseInt(o["totalPages"]) ?? 1), maxPages),
                    indexTotal: index.map { count("totalRecords", in: $0) },
                    indexComplete: index?["backfillComplete"] as? Bool ?? false,
                    coveragePct: index.map { min(max(0, SiteClient.looseInt($0["coveragePct"]) ?? 0), 100) } ?? 0)
    }
}

private final class NoRedirect: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest) async -> URLRequest? {
        nil
    }
}

/// 60 秒内同一查询直接用上次结果（「刷新」跳过）；收到 429 后全局冷却（关掉弹窗重开也不发）
@MainActor
final class RulingIndexService {
    static let ttl: TimeInterval = 60
    static let cooldown: TimeInterval = 5
    static let maxCooldown: TimeInterval = 120
    private let client: RulingIndexClient
    private var cache: [String: (at: Date, page: RulingIndexClient.Page)] = [:]
    private(set) var coolingUntil: Date?
    var now: () -> Date = Date.init

    /// 冷却还剩多少秒（没在冷却是 0）
    var cooldownRemaining: TimeInterval { coolingUntil.map { max(0, $0.timeIntervalSince(now())) } ?? 0 }

    init(client: RulingIndexClient = RulingIndexClient()) {
        self.client = client
    }

    func page(uid: Int, mode: RulingIndexClient.Mode, page: Int, force: Bool = false) async throws -> RulingIndexClient.Page {
        let key = "\(uid):\(mode.rawValue):\(page)"
        if !force, let hit = cache[key], now().timeIntervalSince(hit.at) < Self.ttl { return hit.page }
        guard cooldownRemaining == 0 else {
            throw RulingIndexClient.Failure(message: "查询过于频繁，请稍后再试", isRateLimited: true, retryAfter: cooldownRemaining)
        }
        let result: RulingIndexClient.Page
        do {
            result = try await client.query(uid: uid, mode: mode, page: page)
        } catch let f as RulingIndexClient.Failure where f.isRateLimited {
            let wait = min(max(f.retryAfter ?? Self.cooldown, Self.cooldown), Self.maxCooldown)
            coolingUntil = now().addingTimeInterval(wait)
            throw RulingIndexClient.Failure(message: f.message, isRateLimited: true, retryAfter: wait)
        }
        cache = cache.filter { now().timeIntervalSince($0.value.at) < Self.ttl }
        cache[key] = (now(), result)
        return result
    }
}
