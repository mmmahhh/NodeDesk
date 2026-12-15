import Foundation

@MainActor
protocol FeedSource: AnyObject {
    func feed(category: String, sort: FeedSort, page: Int, query: String?, force: Bool) async throws -> FeedPage
}

extension SiteClient: FeedSource {}

/// 讨论流：频道切换、排序、加载更多、刷新（Task 11，R2/R10）。
@MainActor
final class FeedModel: ObservableObject {
    enum Phase: Equatable {
        case idle, loading, loadingMore
        case failed(String)
    }

    static let sortKey = "feedSort"
    static let hideSoldKey = "feedHideSold"
    static let unreadOnlyKey = "feedUnreadOnly"
    /// 标题里的"已出 / 已售 / 已收……"（取自 nodeseek-modern-board）；前后要是空白、括号或首尾，"出售"之类不会命中
    static let soldPattern = #"(?:^|[\s\[【(（])(?:已出|已售|已收|已满|满了|已结|结束|已交易|出完了?|收到了?|出掉)(?:[\s\]】)）]|$)"#

    @Published private(set) var items: [FeedItem] = []
    @Published private(set) var phase: Phase = .idle
    @Published private(set) var category = "all"
    /// 非 nil 时列表是搜索结果（已规范化）
    @Published private(set) var query: String?
    @Published private(set) var sort: FeedSort
    @Published private(set) var readLog: ReadLog
    @Published var hideSold: Bool { didSet { defaults.set(hideSold, forKey: Self.hideSoldKey) } }
    @Published var unreadOnly: Bool { didSet { defaults.set(unreadOnly, forKey: Self.unreadOnlyKey) } }
    private(set) var nextPage = 1
    private(set) var maxPage = 1

    private let source: FeedSource
    private let defaults: UserDefaults
    private var loadToken = 0
    private var task: Task<Void, Never>?
    private var lastFailed: (page: Int, force: Bool)?

    init(source: FeedSource, defaults: UserDefaults = .standard) {
        self.source = source
        self.defaults = defaults
        sort = defaults.string(forKey: Self.sortKey).flatMap(FeedSort.init) ?? .reply
        readLog = ReadLog(defaults: defaults)
        hideSold = defaults.bool(forKey: Self.hideSoldKey)
        unreadOnly = defaults.bool(forKey: Self.unreadOnlyKey)
    }

    var hasMore: Bool { nextPage <= maxPage }

    func select(category: String) {
        self.category = category
        query = nil
        reload()
    }

    /// 搜索；空串回到原频道。无效（超长）返回 false
    @discardableResult
    func search(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            guard query != nil else { return true }
            query = nil
            reload()
            return true
        }
        guard let q = SiteClient.normalizedQuery(trimmed) else { return false }
        query = q
        reload()
        return true
    }

    func setSort(_ sort: FeedSort) {
        guard sort != self.sort else { return }
        self.sort = sort
        defaults.set(sort.rawValue, forKey: Self.sortKey)
        reload()
    }

    /// 清空后加载第 1 页
    func reload() {
        items = []
        nextPage = 1
        maxPage = 1
        load(page: 1, force: false)
    }

    /// 强制刷新第 1 页，成功后替换整个列表，失败保留旧内容
    func refresh() {
        load(page: 1, force: true)
    }

    func loadMore() {
        // 刷新失败时不自动翻页，否则失败的第 1 页被跳过；等用户点重试
        guard hasMore, !items.isEmpty, lastFailed?.page != 1 else { return }
        switch phase {
        case .loading, .loadingMore: return
        default: load(page: nextPage, force: false)
        }
    }

    /// 重放失败的那次请求（页码和 force 都不变）
    func retry() {
        guard let failed = lastFailed else { return items.isEmpty ? reload() : loadMore() }
        load(page: failed.page, force: failed.force)
    }

    func markRead(_ item: FeedItem) {
        readLog.record(item.postId, comments: item.comments)
    }

    static func isSold(_ title: String) -> Bool {
        title.range(of: soldPattern, options: .regularExpression) != nil
    }

    var isFiltering: Bool { hideSold || (unreadOnly && query == nil) }

    /// 过滤后的列表。keeping：当前打开的帖子永远保留（打开就记为已读，否则会立刻从列表消失）。
    /// 只看未读：置顶不藏，搜索结果不按已读过滤。
    func visibleItems(keeping postId: Int?) -> [FeedItem] {
        guard isFiltering else { return items }
        let byRead = unreadOnly && query == nil
        return items.filter { item in
            if item.postId == postId { return true }
            if hideSold, Self.isSold(item.title) { return false }
            if byRead, !item.isPinned, newReplies(item) == 0 { return false }
            return true
        }
    }

    /// nil = 没读过；0 = 读过且无新回复
    func newReplies(_ item: FeedItem) -> Int? {
        readLog.comments(for: item.postId).map { max(item.comments - $0, 0) }
    }

    private func load(page: Int, force: Bool) {
        loadToken += 1
        let token = loadToken
        task?.cancel()
        phase = page == 1 ? .loading : .loadingMore
        lastFailed = nil
        let category = category, sort = sort, query = query
        task = Task { [weak self, source] in
            do {
                let result = try await source.feed(category: category, sort: sort, page: page, query: query, force: force)
                guard let self, token == self.loadToken else { return }
                self.apply(result, page: page)
            } catch {
                guard let self, token == self.loadToken else { return }
                let e = SiteError.from(error)
                self.phase = e.isSilent ? .idle : .failed(e.localizedDescription)
                if !e.isSilent { self.lastFailed = (page, force) }
            }
        }
    }

    private func apply(_ result: FeedPage, page: Int) {
        if page == 1 {
            var seen = Set<Int>()
            items = result.items.filter { seen.insert($0.postId).inserted }
        } else {
            var seen = Set(items.map(\.postId))
            items += result.items.filter { seen.insert($0.postId).inserted }
        }
        nextPage = page + 1
        maxPage = max(result.maxPage, 1)
        phase = .idle
    }
}

/// 已读记录：postId → 读时的回复数。最多保留 limit 条，超出淘汰最早的。
struct ReadLog: Equatable {
    static let key = "readLog"
    static let limit = 1200

    private(set) var order: [Int] = []
    private(set) var counts: [Int: Int] = [:]
    private let defaults: UserDefaults?

    init(defaults: UserDefaults?) {
        self.defaults = defaults
        // 存成 [[postId, count]]，按写入先后排列
        if let pairs = defaults?.array(forKey: Self.key) as? [[Int]] {
            for pair in pairs where pair.count == 2 {
                order.append(pair[0])
                counts[pair[0]] = pair[1]
            }
        }
    }

    func comments(for postId: Int) -> Int? { counts[postId] }

    mutating func record(_ postId: Int, comments: Int) {
        if counts[postId] != nil { order.removeAll { $0 == postId } }
        order.append(postId)
        counts[postId] = comments
        if order.count > Self.limit {
            let dropped = order.prefix(order.count - Self.limit)
            dropped.forEach { counts.removeValue(forKey: $0) }
            order.removeFirst(dropped.count)
        }
        defaults?.set(order.map { [$0, counts[$0]!] }, forKey: Self.key)
    }

    static func == (a: ReadLog, b: ReadLog) -> Bool { a.order == b.order && a.counts == b.counts }
}
