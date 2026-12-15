import Foundation

enum FeedSort: String, Sendable, CaseIterable {
    case reply      // 按最后回复
    case postTime   // 按发布时间
}

enum NotificationKind: String, Sendable {
    case reply
    case atMe

    var listPath: String { self == .reply ? "/api/notification/reply-to-me/list" : "/api/notification/at-me/list" }
    var markPath: String { self == .reply ? "/api/notification/reply-to-me/markViewed" : "/api/notification/at-me/markViewed" }
    var bodyKey: String { self == .reply ? "replys" : "atMe" }
}

enum WriteAction: Sendable, Equatable {
    case reply(postId: Int)
    case markViewed(NotificationKind)
    case sendMessage(to: Int)
    case messagesViewed(peer: Int)
}

/// 业务接口：路径构造、缓存、写后失效（Task 7）。
@MainActor
final class SiteClient {
    let transport: SiteTransport
    let cache: ResponseCache

    init(transport: SiteTransport, cache: ResponseCache = ResponseCache()) {
        self.transport = transport
        self.cache = cache
    }

    // MARK: - 路径

    private static let categoryPattern = /^[a-z0-9-]{1,32}$/

    static func feedPath(category: String, sort: FeedSort, page: Int) throws -> String {
        guard page >= 1 else { throw SiteError.badPath }
        let suffix = page > 1 ? "/page-\(page)" : ""
        var path: String
        switch category {
        case "all": path = page > 1 ? "/page-\(page)" : "/"
        case "award": path = "/award" + suffix
        default:
            guard category.wholeMatch(of: categoryPattern) != nil else { throw SiteError.badPath }
            path = "/categories/\(category)" + suffix
        }
        if sort == .postTime { path += "?sortBy=postTime" }
        return path
    }

    static func postPath(id: Int, page: Int) throws -> String {
        guard id > 0, page >= 1 else { throw SiteError.badPath }
        return "/post-\(id)-\(page)"
    }

    // MARK: - 写后失效

    static func invalidation(for action: WriteAction) -> @Sendable (String) -> Bool {
        switch action {
        case .reply(let postId):
            return { $0.hasPrefix("post:\(postId):") || $0.hasPrefix("feed:") || $0.hasPrefix("notif:") || $0 == "unread" }
        case .markViewed(let kind):
            return { $0 == "notif:\(kind.rawValue)" || $0 == "unread" }
        case .sendMessage(let uid):
            return { $0 == "dm:with:\(uid)" || $0 == "dm:list" }
        case .messagesViewed(let uid):
            return { $0 == "dm:with:\(uid)" || $0 == "dm:list" || $0 == "unread" }
        }
    }

    // MARK: - 读

    func feed(category: String, sort: FeedSort, page: Int, force: Bool = false) async throws -> FeedPage {
        let path = try Self.feedPath(category: category, sort: sort, page: page)
        return try await cache.value("feed:\(category):\(sort.rawValue):\(page)", force: force) { [transport] in
            let raw = try await transport.http(path, method: "GET", body: nil, headers: [:])
            return try await transport.parseFeed(raw.text)
        }
    }

    func post(id: Int, page: Int, force: Bool = false) async throws -> PostPage {
        let path = try Self.postPath(id: id, page: page)
        return try await cache.value("post:\(id):\(page)", force: force) { [transport] in
            let raw = try await transport.http(path, method: "GET", body: nil, headers: [:])
            return try await transport.parsePost(raw.text, postId: id)
        }
    }

    func prefetch(postId: Int) async {
        _ = try? await post(id: postId, page: 1)
    }

    /// 首页里的站点配置（当前用户、版块列表），不缓存
    func refreshConfig() async throws -> SiteConfig {
        let raw = try await transport.http("/", method: "GET", body: nil, headers: [:])
        guard let config = try await transport.parseFeed(raw.text).config else { throw SiteError.structureChanged }
        return config
    }

    func unreadCount() async throws -> UnreadCounts {
        try await cache.value("unread") { [self] in
            let envelope: UnreadEnvelope = try await getJSON("/api/notification/unread-count")
            return envelope.unreadCount
        }
    }

    func notifications(_ kind: NotificationKind) async throws -> [NotificationItem] {
        let list: NotificationList = try await getJSON(kind.listPath)
        return list.data
    }

    func conversations() async throws -> [ConversationSummary] {
        let list: ConversationList = try await getJSON("/api/notification/message/list")
        return list.msgArray
    }

    func conversation(with uid: Int) async throws -> ConversationHistory {
        guard uid > 0 else { throw SiteError.badPath }
        return try await getJSON("/api/notification/message/with/\(uid)")
    }

    // MARK: - 写

    func reply(postId: Int, content: String) async throws {
        guard postId > 0 else { throw SiteError.badPath }
        try await postJSON("/api/content/new-comment",
                           body: ["content": content, "mode": "new-comment", "postId": postId],
                           invalidating: .reply(postId: postId))
    }

    func markViewed(_ kind: NotificationKind, ids: [Int]) async throws {
        guard !ids.isEmpty else { return }
        try await postJSON(kind.markPath, body: [kind.bodyKey: ids], invalidating: .markViewed(kind))
    }

    func markAllViewed(_ kind: NotificationKind) async throws {
        try await postJSON(kind.markPath + "?all=true", body: nil, invalidating: .markViewed(kind))
    }

    func sendMessage(to uid: Int, content: String) async throws {
        guard uid > 0 else { throw SiteError.badPath }
        try await postJSON("/api/notification/message/send",
                           body: ["receiverUid": uid, "content": content, "markdown": true],
                           invalidating: .sendMessage(to: uid))
    }

    func markMessagesViewed(peer uid: Int, ids: [Int]) async throws {
        guard !ids.isEmpty else { return }
        try await postJSON("/api/notification/message/markViewed", body: ["messages": ids],
                           invalidating: .messagesViewed(peer: uid))
    }

    // MARK: - JSON

    /// 所有 JSON 接口先看外层 success，再解码载荷
    static func decodeAPI<T: Decodable>(_ text: String) throws -> T {
        let data = Data(text.utf8)
        guard let envelope = try? JSONDecoder().decode(APIEnvelope.self, from: data) else { throw SiteError.structureChanged }
        guard envelope.success else { throw SiteError.network(envelope.message ?? "操作失败") }
        do {
            return try JSONDecoder().decode(T.self, from: data)
        } catch {
            throw SiteError.structureChanged
        }
    }

    private func getJSON<T: Decodable>(_ path: String) async throws -> T {
        let raw = try await transport.http(path, method: "GET", body: nil, headers: [:])
        return try Self.decodeAPI(raw.text)
    }

    private func postJSON(_ path: String, body: [String: Any]?, invalidating action: WriteAction) async throws {
        let data = try body.map { try JSONSerialization.data(withJSONObject: $0) }
        let raw = try await transport.http(path, method: "POST", body: data, headers: ["csrf-token": Self.csrfToken()])
        let _: ActionResult = try Self.decodeAPI(raw.text)
        cache.invalidate(where: Self.invalidation(for: action))
    }

    /// 站点前端也是随机生成 16 位字母数字（NS Connect 注释证实，Task 13 手动核对是否被接受）
    static func csrfToken() -> String {
        let alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789")
        var rng = SystemRandomNumberGenerator()
        return String((0..<16).map { _ in alphabet[Int(rng.next(upperBound: UInt(alphabet.count)))] })
    }
}
