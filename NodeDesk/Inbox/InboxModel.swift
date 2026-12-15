import Foundation

@MainActor
protocol InboxSource: AnyObject {
    func notifications(_ kind: NotificationKind) async throws -> [NotificationItem]
    func markViewed(_ kind: NotificationKind, ids: [Int]) async throws
    func markAllViewed(_ kind: NotificationKind) async throws
    func conversations() async throws -> [ConversationSummary]
    func conversation(with uid: Int) async throws -> ConversationHistory
    func sendMessage(to uid: Int, content: String) async throws
    func markMessagesViewed(peer uid: Int, ids: [Int]) async throws
}

extension SiteClient: InboxSource {}

/// 收件箱：回复我的、@我、私信（Task 14）。reset() 换代次，旧结果一律丢弃（R1/R2）。
@MainActor
final class InboxModel: ObservableObject {
    enum Tab: String, CaseIterable, Identifiable {
        case reply, atMe, messages
        var id: String { rawValue }
        var title: String {
            switch self {
            case .reply: "回复我的"
            case .atMe: "@我"
            case .messages: "私信"
            }
        }
    }

    @Published var tab: Tab = .reply
    @Published private(set) var replies: [NotificationItem] = []
    @Published private(set) var mentions: [NotificationItem] = []
    @Published private(set) var conversations: [ConversationSummary] = []
    @Published private(set) var current: ConversationHistory?
    @Published private(set) var currentPeer: Int?
    @Published private(set) var isLoading = false
    @Published private(set) var error: String?
    /// 私信草稿，按对方 uid
    @Published var drafts: [Int: String] = [:]
    /// 每个对话草稿的代次：发送成功清稿时 +1，迟到的图片上传结果据此作废
    private(set) var draftGeneration: [Int: Int] = [:]

    /// 标记已读后通知外面刷新未读数
    var onViewedChange: (() -> Void)?

    private let source: InboxSource
    private var loadToken = 0
    private var conversationToken = 0

    init(source: InboxSource) {
        self.source = source
    }

    func reset() {
        loadToken += 1
        conversationToken += 1
        replies = []
        mentions = []
        conversations = []
        current = nil
        currentPeer = nil
        drafts = [:]
        error = nil
        isLoading = false
    }

    func items(_ kind: NotificationKind) -> [NotificationItem] {
        kind == .reply ? replies : mentions
    }

    func load(_ tab: Tab) {
        loadToken += 1
        let token = loadToken
        isLoading = true
        error = nil
        Task {
            do {
                switch tab {
                case .reply:
                    let list = try await source.notifications(.reply)
                    guard token == loadToken else { return }
                    replies = list
                case .atMe:
                    let list = try await source.notifications(.atMe)
                    guard token == loadToken else { return }
                    mentions = list
                case .messages:
                    let list = try await source.conversations()
                    guard token == loadToken else { return }
                    conversations = list
                }
                isLoading = false
            } catch {
                guard token == loadToken else { return }
                isLoading = false
                let e = SiteError.from(error)
                if !e.isSilent { self.error = e.localizedDescription }
            }
        }
    }

    /// 先在界面标已读，接口失败就恢复
    func markViewed(_ item: NotificationItem, kind: NotificationKind) async {
        guard !item.viewed else { return }
        let token = loadToken
        setViewed([item.id], kind: kind, true)
        do {
            try await source.markViewed(kind, ids: [item.id])
            onViewedChange?()
        } catch {
            guard token == loadToken else { return }
            setViewed([item.id], kind: kind, false)
            let e = SiteError.from(error)
            if !e.isSilent { self.error = e.localizedDescription }
        }
    }

    func markAllViewed(_ kind: NotificationKind) async {
        let token = loadToken
        let unread = items(kind).filter { !$0.viewed }.map(\.id)
        guard !unread.isEmpty else { return }
        setViewed(unread, kind: kind, true)
        do {
            try await source.markAllViewed(kind)
            onViewedChange?()
        } catch {
            guard token == loadToken else { return }
            setViewed(unread, kind: kind, false)
            let e = SiteError.from(error)
            if !e.isSilent { self.error = e.localizedDescription }
        }
    }

    private func setViewed(_ ids: [Int], kind: NotificationKind, _ viewed: Bool) {
        let set = Set(ids)
        let update = { (list: [NotificationItem]) in list.map { set.contains($0.id) ? $0.with(viewed: viewed) : $0 } }
        if kind == .reply { replies = update(replies) } else { mentions = update(mentions) }
    }

    // MARK: - 私信

    func openConversation(with uid: Int, force: Bool = false) {
        conversationToken += 1
        let token = conversationToken
        if currentPeer != uid { current = nil }
        currentPeer = uid
        error = nil
        Task {
            do {
                let history = try await source.conversation(with: uid)
                guard token == conversationToken else { return }
                current = history
                let unread = history.msgArray.filter { !$0.viewed && $0.sender_id == uid }.map(\.id)
                if !unread.isEmpty {
                    try? await source.markMessagesViewed(peer: uid, ids: unread)
                    guard token == conversationToken else { return }
                    onViewedChange?()
                }
            } catch {
                guard token == conversationToken else { return }
                let e = SiteError.from(error)
                if !e.isSilent { self.error = e.localizedDescription }
            }
        }
    }

    func closeConversation() {
        conversationToken += 1
        current = nil
        currentPeer = nil
    }

    /// 失败抛出，调用方保留输入
    func send(_ content: String, to uid: Int) async throws {
        try await source.sendMessage(to: uid, content: content)
        // 发送期间又输入了新内容就保留
        if drafts[uid] == content {
            drafts[uid] = nil
            draftGeneration[uid, default: 0] += 1
        }
        if currentPeer == uid { openConversation(with: uid, force: true) }
    }
}

extension NotificationItem {
    func with(viewed: Bool) -> NotificationItem {
        var copy = self
        copy.viewed = viewed
        return copy
    }
}
