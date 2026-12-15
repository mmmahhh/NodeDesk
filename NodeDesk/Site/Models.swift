import Foundation

// MARK: - 讨论流

struct FeedItem: Decodable, Sendable, Hashable, Identifiable {
    let postId: Int
    let title: String
    let authorUid: Int
    let authorName: String
    let views: Int
    let comments: Int
    let lastCommenter: String?
    let lastActiveISO: String?
    let lastActiveText: String
    let categoryKey: String
    let categoryName: String
    let isPinned: Bool
    let isAward: Bool
    /// 锁定（只读）；老数据没有这个字段
    var isLocked: Bool? = nil

    var id: Int { postId }
}

struct FeedPage: Decodable, Sendable, Hashable {
    let items: [FeedItem]
    let currentPage: Int
    let maxPage: Int
    let config: SiteConfig?
}

struct SiteConfig: Decodable, Sendable, Hashable {
    let pageType: String?
    let user: CurrentUser?
    let allCategory: [Category]?
    let commmentPerPage: Int?
}

struct Category: Decodable, Sendable, Hashable, Identifiable {
    let key: String
    let cn_text: String
    let adminOnly: Bool?

    var id: String { key }
}

/// nodedesk.js 已把站点的 user 对象归一成这两个字段（Task 10 登录后核实原始字段）。
struct CurrentUser: Decodable, Sendable, Hashable {
    let member_id: Int
    let member_name: String
}

// MARK: - 帖子

struct PostPage: Decodable, Sendable, Hashable {
    struct Op: Decodable, Sendable, Hashable {
        let uid: Int
        let name: String
    }

    let postId: Int
    let title: String
    let category: String?
    let categoryWord: String?
    let page: Int
    let pageCount: Int
    let perPage: Int
    let views: Int
    let locked: Bool
    let op: Op
    let comments: [Comment]
    let user: CurrentUser?
    var collected = false
    var collectionCount = 0
}

struct Comment: Decodable, Sendable, Hashable, Identifiable {
    let commentId: Int
    let floor: Int
    let pinned: Bool
    let hot: Bool
    let poster: Poster
    let createdISO: String?
    let createdText: String
    let markdown: String
    /// 已在 nodedesk.js 里按白名单清洗过
    let html: String
    var upvotes: Int
    var likes: Int
    let blocked: Bool
    var upvoted = false
    var liked = false

    var id: Int { commentId }
}

struct Poster: Decodable, Sendable, Hashable {
    let uid: Int
    let name: String
    let avatar: String
    let isOp: Bool
    let isMe: Bool
}

// MARK: - 通知与私信（字段来自 NS Connect 模型，Task 10 实测替换）

struct UnreadCounts: Decodable, Sendable, Hashable {
    var message: Int
    var atMe: Int
    var reply: Int
    var all: Int

    static let zero = UnreadCounts(message: 0, atMe: 0, reply: 0, all: 0)

    init(message: Int, atMe: Int, reply: Int, all: Int) {
        self.message = message
        self.atMe = atMe
        self.reply = reply
        self.all = all
    }

    private enum CodingKeys: String, CodingKey { case message, atMe, reply, all }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        message = try c.decodeIfPresent(Int.self, forKey: .message) ?? 0
        atMe = try c.decodeIfPresent(Int.self, forKey: .atMe) ?? 0
        reply = try c.decodeIfPresent(Int.self, forKey: .reply) ?? 0
        all = try c.decodeIfPresent(Int.self, forKey: .all) ?? (message + atMe + reply)
    }
}

struct UnreadEnvelope: Decodable, Sendable {
    let unreadCount: UnreadCounts
}

struct NotificationItem: Decodable, Sendable, Hashable, Identifiable {
    let id: Int
    var viewed: Bool
    let comment_id: Int?
    let floor_id: Int?
    let created_at: String
    let commenter_id: Int
    let commenter_name: String
    let title: String
    let post_id: Int
    let first_comment_id: Int?

    private enum CodingKeys: String, CodingKey {
        case id, viewed, comment_id, floor_id, created_at, commenter_id, commenter_name, title, post_id, first_comment_id
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(Int.self, forKey: .id)
        viewed = try c.decodeFlexibleBool(forKey: .viewed)
        comment_id = try c.decodeIfPresent(Int.self, forKey: .comment_id)
        floor_id = try c.decodeIfPresent(Int.self, forKey: .floor_id)
        created_at = try c.decode(String.self, forKey: .created_at)
        commenter_id = try c.decode(Int.self, forKey: .commenter_id)
        commenter_name = try c.decode(String.self, forKey: .commenter_name)
        title = try c.decode(String.self, forKey: .title)
        post_id = try c.decode(Int.self, forKey: .post_id)
        first_comment_id = try c.decodeIfPresent(Int.self, forKey: .first_comment_id)
    }
}

/// 只在外层 success == true 之后解码（R：API 业务错误），所以缺省空数组是安全的。
struct NotificationList: Decodable, Sendable {
    let data: [NotificationItem]

    private enum CodingKeys: String, CodingKey { case data }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        data = try c.decodeIfPresent([NotificationItem].self, forKey: .data) ?? []
    }
}

struct ConversationSummary: Decodable, Sendable, Hashable {
    let max_id: Int
    let sender_id: Int
    let sender_name: String
    let receiver_id: Int
    let receiver_name: String
    let content: String
    let created_at: String
    let viewed: Bool

    private enum CodingKeys: String, CodingKey {
        case max_id, sender_id, sender_name, receiver_id, receiver_name, content, created_at, viewed
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        max_id = try c.decode(Int.self, forKey: .max_id)
        sender_id = try c.decode(Int.self, forKey: .sender_id)
        sender_name = try c.decode(String.self, forKey: .sender_name)
        receiver_id = try c.decode(Int.self, forKey: .receiver_id)
        receiver_name = try c.decode(String.self, forKey: .receiver_name)
        content = try c.decode(String.self, forKey: .content)
        created_at = try c.decode(String.self, forKey: .created_at)
        viewed = try c.decodeFlexibleBool(forKey: .viewed)
    }

    /// 会话对方（相对当前用户）
    func peer(me: Int) -> (uid: Int, name: String) {
        sender_id == me ? (receiver_id, receiver_name) : (sender_id, sender_name)
    }
}

struct ConversationList: Decodable, Sendable {
    let msgArray: [ConversationSummary]

    private enum CodingKeys: String, CodingKey { case msgArray }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        msgArray = try c.decodeIfPresent([ConversationSummary].self, forKey: .msgArray) ?? []
    }
}

struct Message: Decodable, Sendable, Hashable, Identifiable {
    let id: Int
    let sender_id: Int
    let receiver_id: Int
    let content: String
    let created_at: String
    let viewed: Bool
    let is_markdown: Bool

    private enum CodingKeys: String, CodingKey { case id, sender_id, receiver_id, content, created_at, viewed, is_markdown }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(Int.self, forKey: .id)
        sender_id = try c.decode(Int.self, forKey: .sender_id)
        receiver_id = try c.decode(Int.self, forKey: .receiver_id)
        content = try c.decode(String.self, forKey: .content)
        created_at = try c.decode(String.self, forKey: .created_at)
        viewed = try c.decodeFlexibleBool(forKey: .viewed)
        is_markdown = (try? c.decodeFlexibleBool(forKey: .is_markdown)) ?? false
    }
}

struct ConversationHistory: Decodable, Sendable {
    struct Peer: Decodable, Sendable, Hashable {
        let member_id: Int
        let member_name: String
    }

    let talkTo: Peer
    let msgArray: [Message]

    private enum CodingKeys: String, CodingKey { case talkTo, msgArray }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        talkTo = try c.decode(Peer.self, forKey: .talkTo)
        msgArray = try c.decodeIfPresent([Message].self, forKey: .msgArray) ?? []
    }
}

/// 所有 JSON 接口的外层：先看 success，再解码载荷。
struct APIEnvelope: Decodable, Sendable {
    let success: Bool
    let message: String?
}

struct ActionResult: Decodable, Sendable {
    let success: Bool
    let message: String?
}

/// 点赞 / 投喂的返回：current 是操作后的计数
struct VoteResult: Decodable, Sendable {
    let current: Int?
}

/// 今日免费投喂额度（该接口不一定带 success 外层，单独宽松解码）
struct FreeLikeQuota: Decodable, Sendable, Equatable {
    let maxFreeLike: Int
    let freeLikeUsed: Int
    var remaining: Int { max(maxFreeLike - freeLikeUsed, 0) }
}

/// 发帖返回；站点是否带 postId 未实测，宽松解码
struct NewPostResult: Decodable, Sendable {
    let postId: Int?
}

/// 帖子里的投票（GET /api/vote/info/<id> 的 vote）。字段按站点 vote.js 核对，未在登录态实测
struct PollInfo: Decodable, Sendable, Equatable {
    struct Item: Decodable, Sendable, Equatable {
        let id: Int
        let text: String
        /// 夹到 0…maxCount：站点没给或给了怪值都不至于算崩
        let count: Int
        let voted: Bool

        static let maxCount = 1_000_000_000

        private enum CodingKeys: String, CodingKey { case vote_item_id, text, count, voted }

        init(id: Int, text: String, count: Int = 0, voted: Bool = false) {
            self.id = id
            self.text = text
            self.count = min(max(count, 0), Self.maxCount)
            self.voted = voted
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            self.init(id: try c.decode(Int.self, forKey: .vote_item_id),
                      text: try c.decode(String.self, forKey: .text),
                      count: try c.decodeIfPresent(Int.self, forKey: .count) ?? 0,
                      voted: try c.decodeFlexibleBoolIfPresent(forKey: .voted))
        }
    }

    let id: Int
    let title: String
    let isPublic: Bool
    let multiple: Bool
    let locked: Bool
    let items: [Item]

    private enum CodingKeys: String, CodingKey { case id, title, isPublic, multiple, locked, items }

    init(id: Int, title: String, isPublic: Bool = true, multiple: Bool = false, locked: Bool = false, items: [Item]) {
        self.id = id
        self.title = title
        self.isPublic = isPublic
        self.multiple = multiple
        self.locked = locked
        self.items = items
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(id: try c.decode(Int.self, forKey: .id), title: try c.decode(String.self, forKey: .title),
                  isPublic: try c.decodeFlexibleBoolIfPresent(forKey: .isPublic),
                  multiple: try c.decodeFlexibleBoolIfPresent(forKey: .multiple),
                  locked: try c.decodeFlexibleBoolIfPresent(forKey: .locked), items: try c.decode([Item].self, forKey: .items))
    }

    /// 同站点：投过才显示结果
    var hasVoted: Bool { items.contains(where: \.voted) }

    var total: Int {
        items.reduce(0) { sum, item in
            let (r, overflow) = sum.addingReportingOverflow(item.count)
            return overflow ? Int.max : r
        }
    }

    /// 0…100 的整数；零票时 0
    func percent(_ item: Item) -> Int {
        let total = total
        guard total > 0 else { return 0 }
        return min(max(Int((Double(item.count) * 100 / Double(total)).rounded()), 0), 100)
    }
}

struct PollInfoEnvelope: Decodable, Sendable { let vote: PollInfo }

struct PollCreated: Decodable, Sendable {
    struct Vote: Decodable, Sendable { let id: Int }
    let vote: Vote?
}

/// 站点明确拒绝了投票相关的写请求（可以放心重试）
struct PollRejected: Error, Equatable { let message: String }

/// 发起投票时填的内容；校验文案同站点编辑器
struct PollDraft: Equatable, Sendable {
    var title = ""
    var items = ["", ""]
    var single = true
    var isPublic = true

    var trimmedTitle: String { title.trimmingCharacters(in: .whitespacesAndNewlines) }
    var trimmedItems: [String] { items.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) } }

    var validationMessage: String? {
        if trimmedTitle.isEmpty { return "标题不可以为空白" }
        if items.isEmpty || trimmedItems.contains(where: \.isEmpty) { return "不可以有空白选项" }
        return nil
    }

    /// 插进正文的写法（同站点编辑器，前后留空格）
    static func embed(id: Int) -> String { " nsapp://vote?id=\(id) " }
}

struct UserProfile: Decodable, Sendable, Hashable {
    struct Role: Decodable, Sendable, Hashable {
        let display_text: String
    }
    let member_id: Int
    let member_name: String
    let rank: Int?
    let coin: Int?
    let stardust: Int?
    let bio: String?
    let created_at: String?
    let nPost: Int?
    let nComment: Int?
    let follows: Int?
    let fans: Int?
    let roles: [Role]?
    /// 登录后网页用 user.followed 判断是否已关注；字段来源未实测
    let followed: Bool?
}

struct UserProfileEnvelope: Decodable, Sendable {
    let detail: UserProfile
}

struct UserDiscussion: Decodable, Sendable, Hashable, Identifiable {
    let post_id: Int
    let title: String
    let rank: Int?
    var id: Int { post_id }
}

struct UserComment: Decodable, Sendable, Hashable, Identifiable {
    let post_id: Int
    let floor_id: Int
    let title: String
    let text: String
    var id: String { "\(post_id)#\(floor_id)" }
}

struct UserDiscussionList: Decodable, Sendable { let discussions: [UserDiscussion] }
struct UserCommentList: Decodable, Sendable { let comments: [UserComment] }

// MARK: - HTTP 层（nodedesk.js request 的返回）

struct HTTPRaw: Decodable, Sendable, Equatable {
    let status: Int
    let retryAfter: String?
    let challenge: Bool
    let loginRequired: Bool
    let text: String
}

// MARK: - helpers

extension KeyedDecodingContainer {
    /// 站点有时用 0/1，有时用 true/false
    func decodeFlexibleBool(forKey key: Key) throws -> Bool {
        if let b = try? decode(Bool.self, forKey: key) { return b }
        if let i = try? decode(Int.self, forKey: key) { return i != 0 }
        if let s = try? decode(String.self, forKey: key) { return s == "1" || s.lowercased() == "true" }
        if try decodeNil(forKey: key) { return false }
        throw DecodingError.typeMismatch(Bool.self, .init(codingPath: codingPath + [key], debugDescription: "expected bool/int"))
    }

    /// 缺字段当 false；字段在但类型不对仍然报错
    func decodeFlexibleBoolIfPresent(forKey key: Key) throws -> Bool {
        contains(key) ? try decodeFlexibleBool(forKey: key) : false
    }
}
