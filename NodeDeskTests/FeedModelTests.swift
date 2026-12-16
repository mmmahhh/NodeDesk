import Testing
import Foundation
@testable import NodeDesk

func feedItem(_ id: Int, comments: Int = 0) -> FeedItem {
    FeedItem(postId: id, title: "t\(id)", authorUid: 1, authorName: "a", views: 0, comments: comments, lastCommenter: nil,
             lastActiveISO: nil, lastActiveText: "", categoryKey: "daily", categoryName: "日常", isPinned: false, isAward: false)
}

/// 每次请求挂起，由测试决定按什么顺序、什么结果完成
@MainActor
final class FakeFeedSource: FeedSource {
    struct Request: Equatable { let category: String; let sort: FeedSort; let page: Int; let force: Bool }
    var requests: [Request] = []
    var queries: [String?] = []
    private var pending: [CheckedContinuation<FeedPage, Error>] = []

    var scopes: [String?] = []
    func feed(category: String, sort: FeedSort, page: Int, query: String?, scope: String?, force: Bool) async throws -> FeedPage {
        requests.append(.init(category: category, sort: sort, page: page, force: force))
        queries.append(query)
        scopes.append(scope)
        return try await withCheckedThrowingContinuation { pending.append($0) }
    }

    func hot(range: HotRange, force: Bool) async throws -> FeedPage {
        requests.append(.init(category: "hot:\(range.rawValue)", sort: .reply, page: 1, force: force))
        queries.append(nil)
        return try await withCheckedThrowingContinuation { pending.append($0) }
    }

    func lottery(sort: FeedSort, page: Int, force: Bool) async throws -> FeedPage {
        requests.append(.init(category: "lottery", sort: sort, page: page, force: force))
        queries.append(nil)
        return try await withCheckedThrowingContinuation { pending.append($0) }
    }

    var waiting: Int { pending.count }

    func complete(_ index: Int = 0, ids: [Int], maxPage: Int = 5) {
        pending.remove(at: index).resume(returning: FeedPage(items: ids.map { feedItem($0) }, currentPage: 1, maxPage: maxPage, config: nil))
    }

    func complete(_ index: Int = 0, items: [FeedItem], maxPage: Int = 5) {
        pending.remove(at: index).resume(returning: FeedPage(items: items, currentPage: 1, maxPage: maxPage, config: nil))
    }

    func fail(_ index: Int = 0) {
        pending.remove(at: index).resume(throwing: SiteError.http(500))
    }
}

@MainActor
@Suite struct FeedModelTests {
    let defaults: UserDefaults = {
        let d = UserDefaults(suiteName: "FeedModelTests-\(UUID().uuidString)")!
        return d
    }()

    private func settle(_ model: FeedModel) async {
        await yieldUntil { model.phase != .loading && model.phase != .loadingMore }
    }

    @Test func staleCategoryResultIsDropped() async {
        let src = FakeFeedSource()
        let model = FeedModel(source: src, defaults: defaults)
        model.select(category: "tech")
        await yieldUntil { src.waiting == 1 }
        model.select(category: "daily")
        await yieldUntil { src.waiting == 2 }
        src.complete(1, ids: [2])   // 新频道先回来
        await settle(model)
        src.complete(0, ids: [1])   // 旧频道晚到
        for _ in 0..<20 { await Task.yield() }
        #expect(model.items.map(\.postId) == [2])
        #expect(model.category == "daily")
    }

    @Test func duplicatesAcrossPagesAreDropped() async {
        let src = FakeFeedSource()
        let model = FeedModel(source: src, defaults: defaults)
        model.reload()
        await yieldUntil { src.waiting == 1 }
        src.complete(ids: [1, 2, 3])
        await settle(model)
        model.loadMore()
        await yieldUntil { src.waiting == 1 }
        src.complete(ids: [3, 4])
        await settle(model)
        #expect(model.items.map(\.postId) == [1, 2, 3, 4])
        #expect(src.requests.map(\.page) == [1, 2])
    }

    @Test func failedPageIsRetriedWithSamePage() async {
        let src = FakeFeedSource()
        let model = FeedModel(source: src, defaults: defaults)
        model.reload()
        await yieldUntil { src.waiting == 1 }
        src.complete(ids: [1])
        await settle(model)
        model.loadMore()
        await yieldUntil { src.waiting == 1 }
        src.fail()
        await yieldUntil { if case .failed = model.phase { true } else { false } }
        model.retry()
        await yieldUntil { src.waiting == 1 }
        #expect(src.requests.map(\.page) == [1, 2, 2])
    }

    @Test func stopsAtMaxPage() async {
        let src = FakeFeedSource()
        let model = FeedModel(source: src, defaults: defaults)
        model.reload()
        await yieldUntil { src.waiting == 1 }
        src.complete(ids: [1], maxPage: 1)
        await settle(model)
        model.loadMore()
        for _ in 0..<10 { await Task.yield() }
        #expect(src.requests.count == 1)
        #expect(!model.hasMore)
    }

    @Test func refreshReplacesListAndBeatsOldLoadMore() async {
        let src = FakeFeedSource()
        let model = FeedModel(source: src, defaults: defaults)
        model.reload()
        await yieldUntil { src.waiting == 1 }
        src.complete(ids: [1, 2])
        await settle(model)
        model.loadMore()
        await yieldUntil { src.waiting == 1 }
        model.refresh()                    // R10：刷新换代次
        await yieldUntil { src.waiting == 2 }
        #expect(src.requests.last == .init(category: "all", sort: .reply, page: 1, force: true))
        src.complete(1, ids: [9, 1])
        await settle(model)
        src.complete(0, ids: [3])          // 旧的 loadMore 晚到
        for _ in 0..<20 { await Task.yield() }
        #expect(model.items.map(\.postId) == [9, 1])
        #expect(model.nextPage == 2)
    }

    @Test func retryAfterFailedRefreshReplaysRefresh() async {
        let src = FakeFeedSource()
        let model = FeedModel(source: src, defaults: defaults)
        model.reload()
        await yieldUntil { src.waiting == 1 }
        src.complete(ids: [1])
        await settle(model)
        model.refresh()
        await yieldUntil { src.waiting == 1 }
        src.fail()
        await yieldUntil { if case .failed = model.phase { true } else { false } }
        model.retry()
        await yieldUntil { src.waiting == 1 }
        #expect(src.requests.last == .init(category: "all", sort: .reply, page: 1, force: true))
    }

    @Test func loadMoreWaitsForRetryAfterFailedRefresh() async {
        let src = FakeFeedSource()
        let model = FeedModel(source: src, defaults: defaults)
        model.reload()
        await yieldUntil { src.waiting == 1 }
        src.complete(ids: [1])
        await settle(model)
        model.refresh()
        await yieldUntil { src.waiting == 1 }
        src.fail()
        await yieldUntil { if case .failed = model.phase { true } else { false } }
        let count = src.requests.count
        model.loadMore()
        #expect(src.requests.count == count)
    }

    @Test func searchThenClearReturnsToChannel() async {
        let src = FakeFeedSource()
        let model = FeedModel(source: src, defaults: defaults)
        model.select(category: "tech")
        await yieldUntil { src.waiting == 1 }
        src.complete(ids: [1])
        await settle(model)
        #expect(model.search("  vps   优惠 "))
        await yieldUntil { src.waiting == 1 }
        #expect(model.query == "vps 优惠")
        #expect(src.queries.last == "vps 优惠")
        src.complete(ids: [9])
        await settle(model)
        #expect(model.items.map(\.postId) == [9])
        #expect(!model.search(String(repeating: "a", count: 101)))   // 超长拒绝，保持原搜索
        #expect(model.query == "vps 优惠")
        model.search("")
        await yieldUntil { src.waiting == 1 }
        #expect(model.query == nil)
        #expect(src.queries.last == .some(nil))
        #expect(src.requests.last?.category == "tech")
    }

    @Test func reselectingChannelLeavesSearch() async {
        let src = FakeFeedSource()
        let model = FeedModel(source: src, defaults: defaults)
        model.select(category: "all")
        await yieldUntil { src.waiting == 1 }
        src.complete(ids: [1])
        await settle(model)
        let before = src.requests.count
        model.reselect(category: "all")                        // 没在搜索：不重载
        #expect(src.requests.count == before)
        model.search("vps")
        await yieldUntil { src.waiting == 1 }
        src.complete(ids: [9])
        await settle(model)
        model.reselect(category: "tech")                       // 不是当前频道：交给正常切换
        #expect(model.query == "vps")
        model.reselect(category: "all")                        // 再点当前频道：回到频道
        await yieldUntil { src.waiting == 1 }
        #expect(model.query == nil && model.searchScope == nil)
        #expect(src.queries.last == .some(nil) && src.requests.last?.category == "all")
    }

    @Test func switchingSearchDropsStaleResult() async {
        let src = FakeFeedSource()
        let model = FeedModel(source: src, defaults: defaults)
        model.search("a")
        await yieldUntil { src.waiting == 1 }
        model.search("b")
        await yieldUntil { src.waiting == 2 }
        src.complete(1, ids: [2])
        await settle(model)
        src.complete(0, ids: [1])                 // 旧搜索晚到
        for _ in 0..<20 { await Task.yield() }
        #expect(model.items.map(\.postId) == [2])
    }

    @Test func sortIsPersisted() async {
        let src = FakeFeedSource()
        let model = FeedModel(source: src, defaults: defaults)
        model.setSort(.postTime)
        await yieldUntil { src.waiting == 1 }
        #expect(src.requests.last?.sort == .postTime)
        #expect(FeedModel(source: src, defaults: defaults).sort == .postTime)
    }

    @Test func readLogTracksNewRepliesAndEvicts() {
        var log = ReadLog(defaults: defaults)
        log.record(1, comments: 5)
        #expect(log.comments(for: 1) == 5)
        #expect(ReadLog(defaults: defaults).comments(for: 1) == 5)
        for id in 2...(ReadLog.limit + 1) { log.record(id, comments: 0) }
        #expect(log.comments(for: 1) == nil)          // 最早的被淘汰
        #expect(log.comments(for: 2) == 0)
        #expect(log.order.count == ReadLog.limit)
        log.record(2, comments: 3)                    // 重新读过移到最后
        #expect(log.order.last == 2)
    }

    @Test func newRepliesCount() async {
        let model = FeedModel(source: FakeFeedSource(), defaults: defaults)
        #expect(model.newReplies(feedItem(7, comments: 4)) == nil)
        model.markRead(feedItem(7, comments: 4))
        #expect(model.newReplies(feedItem(7, comments: 6)) == 2)
    }
}
