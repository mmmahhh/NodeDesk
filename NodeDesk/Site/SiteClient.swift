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

enum VoteKind: String, Sendable {
    case upvote   // 点赞
    case like     // 投喂鸡腿
}

enum WriteAction: Sendable, Equatable {
    case reply(postId: Int)
    case vote(postId: Int)
    case collect(postId: Int)
    case newDiscussion
    case follow(uid: Int)
    case markViewed(NotificationKind)
    case sendMessage(to: Int)
    case messagesViewed(peer: Int)
    case checkIn(uid: Int)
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

    static let categoryPattern = /^[a-z0-9-]{1,32}$/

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

    static let maxQueryLength = 100

    /// 去首尾空白、合并连续空白；空串或超长返回 nil
    static func normalizedQuery(_ query: String) -> String? {
        let q = query.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard !q.isEmpty, q.count <= maxQueryLength else { return nil }
        return q
    }

    /// category：搜索范围，nil 或 "all" 为全站
    static func searchPath(query: String, category: String? = nil, sort: FeedSort, page: Int) throws -> String {
        guard page >= 1, let q = normalizedQuery(query) else { throw SiteError.badPath }
        let scope = category == "all" ? nil : category
        if let scope, scope.wholeMatch(of: categoryPattern) == nil { throw SiteError.badPath }
        var comps = URLComponents()
        comps.path = "/search"
        comps.queryItems = [URLQueryItem(name: "q", value: q)]
            + (scope.map { [URLQueryItem(name: "category", value: $0)] } ?? [])
            + [URLQueryItem(name: "page", value: String(page))]
            + (sort == .postTime ? [URLQueryItem(name: "sortBy", value: "postTime")] : [])
        // URLComponents 不编码 & + = 之类，搜索词里出现会被当成参数分隔
        comps.percentEncodedQuery = comps.percentEncodedQuery?
            .replacingOccurrences(of: "+", with: "%2B")
        guard let path = comps.string else { throw SiteError.badPath }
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
            return { $0.hasPrefix("post:\(postId):") || $0.hasPrefix("feed:") || $0.hasPrefix("search:")
                || $0.hasPrefix("hot:") || $0.hasPrefix("user:") || $0.hasPrefix("notif:") || $0 == "unread" }
        case .vote(let postId), .collect(let postId):
            return { $0.hasPrefix("post:\(postId):") }
        case .newDiscussion:
            return { $0.hasPrefix("feed:") || $0.hasPrefix("search:") || $0.hasPrefix("hot:") || $0.hasPrefix("user:") }
        case .follow(let uid):
            return { $0 == "user:\(uid):info" }
        case .markViewed(let kind):
            return { $0 == "notif:\(kind.rawValue)" || $0 == "unread" }
        case .sendMessage(let uid):
            return { $0 == "dm:with:\(uid)" || $0 == "dm:list" }
        case .messagesViewed(let uid):
            return { $0 == "dm:with:\(uid)" || $0 == "dm:list" || $0 == "unread" }
        case .checkIn(let uid):
            return { $0 == "user:\(uid):info" }
        }
    }

    // MARK: - 读

    /// query 非空时是搜索；搜索和普通列表用不同的缓存前缀，不会互相命中
    func feed(category: String, sort: FeedSort, page: Int, query: String? = nil, scope: String? = nil,
              force: Bool = false) async throws -> FeedPage {
        let path: String
        let key: String
        if let query {
            path = try Self.searchPath(query: query, category: scope, sort: sort, page: page)
            key = "search:\(scope ?? "all"):\(Self.normalizedQuery(query) ?? ""):\(sort.rawValue):\(page)"
        } else {
            path = try Self.feedPath(category: category, sort: sort, page: page)
            key = "feed:\(category):\(sort.rawValue):\(page)"
        }
        return try await cache.value(key, force: force) { [transport] in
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

    func userInfo(uid: Int) async throws -> UserProfile {
        guard uid > 0 else { throw SiteError.badPath }
        return try await cache.value("user:\(uid):info") { [self] in
            let envelope: UserProfileEnvelope = try await getJSON("/api/account/getInfo/\(uid)")
            return envelope.detail
        }
    }

    /// 阅读页楼层徽标：不经响应缓存（结果由 ReaderModel 自己记着，不挤掉别的缓存条目）
    func userBadge(uid: Int) async throws -> UserBadge {
        guard uid > 0 else { throw SiteError.badPath }
        let envelope: UserProfileEnvelope = try await getJSON("/api/account/getInfo/\(uid)")
        let rank = envelope.detail.rank.flatMap { (0...100).contains($0) ? $0 : nil }
        return UserBadge(rank: rank, joinedAt: envelope.detail.created_at.flatMap(TimeText.date))
    }

    func userDiscussions(uid: Int, page: Int) async throws -> [UserDiscussion] {
        guard uid > 0, page >= 1 else { throw SiteError.badPath }
        return try await cache.value("user:\(uid):posts:\(page)") { [self] in
            let list: UserDiscussionList = try await getJSON("/api/content/list-discussions?uid=\(uid)&page=\(page)")
            return list.discussions
        }
    }

    func userComments(uid: Int, page: Int) async throws -> [UserComment] {
        guard uid > 0, page >= 1 else { throw SiteError.badPath }
        return try await cache.value("user:\(uid):comments:\(page)") { [self] in
            let list: UserCommentList = try await getJSON("/api/content/list-comments?uid=\(uid)&page=\(page)")
            return list.comments
        }
    }

    /// 今日免费投喂额度：不走缓存（额度随时会变）
    func freeLikeQuota() async throws -> FreeLikeQuota {
        let raw = try await transport.http("/api/progress/today?scope=freelike", method: "GET", body: nil, headers: [:])
        guard let quota = try? JSONDecoder().decode(FreeLikeQuota.self, from: Data(raw.text.utf8)) else {
            throw SiteError.structureChanged
        }
        return quota
    }

    /// 站点投票接口要的签名头：值留空，页面脚本（nodedesk.js）按官网 vote.js 的算法现算现填
    static let signedRequest = ["x-dynamic-sign": ""]

    /// 帖子里的投票：不缓存（票数随时变）
    func pollInfo(id: Int) async throws -> PollInfo {
        guard id > 0 else { throw SiteError.badPath }
        let raw = try await transport.http("/api/vote/info/\(id)", method: "GET", body: nil, headers: Self.signedRequest)
        let envelope: PollInfoEnvelope = try Self.decodeAPI(raw.text)
        return envelope.vote
    }

    /// 投票（提交后不可修改）；调用方先让用户确认。站点明确拒绝抛 PollRejected，其他失败结果不明
    func votePoll(itemIds: [Int]) async throws {
        guard !itemIds.isEmpty, itemIds.allSatisfy({ $0 > 0 }), Set(itemIds).count == itemIds.count else { throw SiteError.badPath }
        _ = try await signedPollWrite("/api/vote/voteforitem", body: ["ids": itemIds])
    }

    /// 创建投票（站点编辑器同款接口），返回投票 id；创建后不可修改，调用方先让用户确认
    func createPoll(_ poll: PollDraft) async throws -> Int {
        guard poll.validationMessage == nil else { throw SiteError.badPath }
        let text = try await signedPollWrite("/api/vote/info", body: ["title": poll.trimmedTitle, "multiple": !poll.single,
                                                                       "isPublic": poll.isPublic, "items": poll.trimmedItems])
        let result: PollCreated = try Self.decodeAPI(text)
        guard let id = result.vote?.id, id > 0 else { throw SiteError.structureChanged }
        return id
    }

    /// 投票接口的写请求：带签名、不自动重发。站点明确回了 success:false 才能确定没生效，抛 PollRejected
    private func signedPollWrite(_ path: String, body: [String: Any]) async throws -> String {
        let data = try JSONSerialization.data(withJSONObject: body)
        // 非 2xx 抛出的 SiteError.network 和超时（也是 network）分不开，交给调用方当结果不明
        let raw = try await transport.http(path, method: "POST", body: data, headers: Self.signedRequest)
        // 看不懂的回应不算成功：交给调用方当结果不明
        guard let envelope = try? JSONDecoder().decode(APIEnvelope.self, from: Data(raw.text.utf8)) else { throw SiteError.structureChanged }
        guard envelope.success else { throw PollRejected(message: envelope.message ?? "操作失败") }
        return raw.text
    }

    // MARK: - 写

    /// 点赞 / 投喂；返回操作后的计数（站点没给就是 nil）
    func vote(_ kind: VoteKind, commentId: Int, postId: Int) async throws -> Int? {
        guard commentId > 0, postId > 0 else { throw SiteError.badPath }
        let result: VoteResult = try await postJSON("/api/statistics/\(kind.rawValue)",
                                                    body: ["commentId": commentId, "action": "add"],
                                                    invalidating: .vote(postId: postId))
        return result.current
    }

    /// 收藏 / 取消收藏；返回站点确认后的状态
    func setCollected(_ collected: Bool, postId: Int) async throws -> Bool {
        guard postId > 0 else { throw SiteError.badPath }
        let result: ActionResult = try await postJSON("/api/statistics/collection",
                                                      body: ["postId": postId, "action": collected ? "add" : "remove"],
                                                      invalidating: .collect(postId: postId))
        switch result.message {
        case "added": return true
        case "removed": return false
        default: return collected
        }
    }

    /// 发新帖；返回新帖 id（站点没给就是 nil）。rank 是阅读限制：0 公开、1…20 需要的等级、255 私有
    func newDiscussion(title: String, category: String, content: String, rank: Int) async throws -> Int? {
        guard category.wholeMatch(of: Self.categoryPattern) != nil, ReadLimit.isValid(rank) else { throw SiteError.badPath }
        let result: NewPostResult = try await postJSON("/api/content/new-discussion",
                                                       body: ["title": title, "category": category, "content": content,
                                                              "mode": "new-discussion", "rank": rank],
                                                       invalidating: .newDiscussion)
        return result.postId
    }

    func setFollowing(_ follow: Bool, uid: Int) async throws {
        guard uid > 0 else { throw SiteError.badPath }
        let _: ActionResult = try await postJSON(follow ? "/api/fans/add" : "/api/fans/del",
                                                 body: ["followed_member_id": uid], invalidating: .follow(uid: uid))
    }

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
        let _: ActionResult = try await postJSON(path, body: body, invalidating: action)
    }

    private func postJSON<T: Decodable>(_ path: String, body: [String: Any]?, invalidating action: WriteAction) async throws -> T {
        let data = try body.map { try JSONSerialization.data(withJSONObject: $0) }
        let raw = try await transport.http(path, method: "POST", body: data, headers: ["csrf-token": Self.csrfToken()])
        let result: T = try Self.decodeAPI(raw.text)
        cache.invalidate(where: Self.invalidation(for: action))
        return result
    }

    /// 站点前端也是随机生成 16 位字母数字（NS Connect 注释证实，Task 13 手动核对是否被接受）
    static func csrfToken() -> String {
        let alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789")
        var rng = SystemRandomNumberGenerator()
        return String((0..<16).map { _ in alphabet[Int(rng.next(upperBound: UInt(alphabet.count)))] })
    }
}
