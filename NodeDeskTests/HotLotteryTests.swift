import Testing
import Foundation
@testable import NodeDesk

@MainActor
private func item(_ id: Int, _ title: String = "t", comments: Int = 0, views: Int = 0, active: Date? = nil,
                  pinned: Bool = false, award: Bool = false, locked: Bool? = nil) -> FeedItem {
    var i = FeedItem(postId: id, title: title, authorUid: 1, authorName: "a", views: views, comments: comments, lastCommenter: nil,
                     lastActiveISO: active.map { ISO8601DateFormatter().string(from: $0) }, lastActiveText: "",
                     categoryKey: "daily", categoryName: "日常", isPinned: pinned, isAward: award)
    i.isLocked = locked
    return i
}

@MainActor
@Suite struct HotLotteryTests {
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    // MARK: 热门

    @Test func samplePagesMatchScript() {
        #expect(HotRange.h24.samplePages.reply == [1, 2, 3, 5, 8])
        #expect(HotRange.h24.samplePages.post == [1, 3, 7, 14])
        #expect(HotRange.all.samplePages.post == [1, 25, 65])
        #expect(HotRange.all.includesAward && !HotRange.d7.includesAward)
    }

    @Test func scoreFollowsFormula() {
        // 4 条回复、0 浏览、2 小时前活跃、就是最新帖：(4*11 + 2*8) / (2+2)^0.38 * 1.08
        let i = item(100, comments: 4, active: now.addingTimeInterval(-7200))
        let expected = Int((60 / pow(4, 0.38) * 1.08).rounded())
        #expect(HotScore.score(i, maxPostId: 100, range: .h24, now: now) == expected)
        // 没时间按 12 小时算；精品 ×1.18；很旧的帖子 ×0.6
        let award = item(100, comments: 4, award: true)
        #expect(HotScore.score(award, maxPostId: 100, range: .h24, now: now) == Int((60 / pow(14, 0.38) * 1.08 * 1.18).rounded()))
        #expect(HotScore.score(item(1, comments: 4), maxPostId: 100_000, range: .h24, now: now) == Int((60 / pow(14, 0.38) * 0.6).rounded()))
    }

    @Test func rankDedupesFiltersAndSorts() {
        let hourAgo = now.addingTimeInterval(-3600)
        let pages = [
            [item(1, comments: 2, active: hourAgo), item(2, comments: 50, active: hourAgo, pinned: true)],
            [item(1, comments: 9, views: 10, active: hourAgo), item(3, comments: 1, active: hourAgo),
             item(4, comments: 99, active: now.addingTimeInterval(-30 * 3600)), item(5, comments: 0)],
        ]
        let ranked = HotScore.rank(pages, range: .h24, now: now)
        #expect(ranked.map(\.postId) == [1, 3, 5])           // 置顶跳过、30 小时前的出窗、没时间的保留
        #expect(ranked[0].comments == 9)                      // 重复的取回复多的那份
        #expect(HotScore.rank(pages, range: .all, now: now).map(\.postId).first == 4)
    }

    // MARK: 抽奖

    @Test func lotteryTitles() {
        for t in ["抽奖送 3 台鸡", "【福利】送 VPS 一台", "抽3台小鸡", "春节抽奖，回帖即可", "已开奖：感谢参与", "(白嫖) 一年域名"] {
            #expect(Lottery.isLottery(t), "\(t)")
        }
        for t in ["", "如何抽奖？", "抽奖脚本更新到 2.0", "吐槽一下最近抽奖太多", "论坛抽奖功能建议", "出一台 VPS", "【抽奖助手】插件"] {
            #expect(!Lottery.isLottery(t), "\(t)")
        }
        // 只提到抽奖，没有命中排除项也算
        #expect(Lottery.isLottery("周末来个抽奖"))
        #expect(!Lottery.isLottery("一个油猴脚本：抽奖"))
    }

    @Test func endedByTitleOrLock() {
        #expect(Lottery.isEnded(item(1, "抽奖送鸡 已开奖")))
        #expect(Lottery.isEnded(item(1, "抽奖送鸡", locked: true)))
        #expect(!Lottery.isEnded(item(1, "抽奖送鸡", locked: false)))
        #expect(!Lottery.isEnded(item(1, "抽奖送鸡")))
    }

    @Test func mergeFiltersDedupesAndSorts() {
        let early = now.addingTimeInterval(-600), late = now
        let search = [item(10, "抽奖送鸡", comments: 1, active: late), item(11, "如何抽奖", active: late),
                      item(12, "【福利】送号", active: early, pinned: true)]
        let home = [item(10, "抽奖送鸡", comments: 5, active: late), item(13, "【福利】送号", active: early), item(14, "随便聊聊")]
        let byReply = Lottery.merge([search, home], sort: .reply)
        #expect(byReply.map(\.postId) == [10, 13])
        #expect(byReply[0].comments == 5)
        #expect(Lottery.merge([search, home], sort: .postTime).map(\.postId) == [13, 10])
    }
}

/// SiteClient 的热门采样和抽奖合并（假传输，不联网）
@MainActor
@Suite struct HotLotteryClientTests {
    private func setUp(_ t: FakeTransport, paths: [String], items: (String) -> [FeedItem]) {
        for p in paths {
            t.responses[p] = "P:\(p)"
            t.feedItems["P:\(p)"] = items(p)
        }
    }

    private func hotPaths(_ range: HotRange) throws -> [String] {
        try range.samplePages.reply.map { try SiteClient.feedPath(category: "all", sort: .reply, page: $0) }
            + range.samplePages.post.map { try SiteClient.feedPath(category: "all", sort: .postTime, page: $0) }
    }

    @Test func hotSamplesEveryPageAndCaches() async throws {
        let t = FakeTransport()
        let paths = try hotPaths(.h6)
        setUp(t, paths: paths) { p in [item(paths.firstIndex(of: p)! + 1, comments: 3)] }
        let client = SiteClient(transport: t)
        let page = try await client.hot(range: .h6)
        #expect(Set(t.calls.map(\.path)) == Set(paths) && t.calls.count == 5)
        #expect(page.items.count == 5 && page.maxPage == 1)

        _ = try await client.hot(range: .h6)
        #expect(t.calls.count == 5)                           // 120 秒内命中缓存
        _ = try await client.hot(range: .h6, force: true)
        #expect(t.calls.count == 10)                          // 强制刷新连每页的缓存也绕过

        client.cache.invalidate(where: SiteClient.invalidation(for: .reply(postId: 1)))
        _ = try await client.hot(range: .h6)
        #expect(t.calls.count == 15)                          // 回复后热门失效
    }

    @Test func hotStopsSamplingWhenRateLimited() async throws {
        let t = FakeTransport()
        let paths = try hotPaths(.h24)
        setUp(t, paths: paths) { _ in [item(1, comments: 1)] }
        t.errors["/"] = SiteError.rateLimited(5)
        let page = try await SiteClient(transport: t).hot(range: .h24)
        #expect(t.calls.count == 2)                           // 第一批之后不再发
        #expect(page.items.map(\.postId) == [1])
    }

    @Test(arguments: [SiteError.challenge, SiteError.http(503)])
    func hotStopsOnOverloadOrChallenge(_ error: SiteError) async throws {
        let t = FakeTransport()
        let paths = try hotPaths(.d7)
        setUp(t, paths: paths) { _ in [item(1)] }
        t.errors[paths[1]] = error
        _ = try await SiteClient(transport: t).hot(range: .d7)
        #expect(t.calls.count == 2)
    }

    @Test(arguments: [SiteError.rateLimited(5), SiteError.challenge, SiteError.http(503)])
    func allFailedReportsStopReason(_ error: SiteError) async throws {
        let t = FakeTransport()
        let paths = try hotPaths(.d7)
        t.errors[paths[0]] = SiteError.http(404)
        t.errors[paths[1]] = error
        await #expect(throws: error) { try await SiteClient(transport: t).hot(range: .d7) }
        #expect(t.calls.count == 2)
    }

    @Test func cancellingHotStopsRemainingBatches() async throws {
        let t = FakeTransport()
        let paths = try hotPaths(.d7)
        setUp(t, paths: paths) { _ in [item(1)] }
        let client = SiteClient(transport: t)
        let task = Task { try await client.hot(range: .d7) }
        await yieldUntil { t.calls.count == 2 }               // 第一批发完，正在批间等待
        task.cancel()
        await #expect(throws: (any Error).self) { try await task.value }
        try await Task.sleep(for: .milliseconds(400))
        #expect(t.calls.count == 2)
    }

    @Test func cancelledLotterySendsNothing() async throws {
        let t = FakeTransport()
        let client = SiteClient(transport: t)
        let task = Task { try await client.lottery(sort: .reply, page: 1) }
        task.cancel()
        await #expect(throws: SiteError.cancelled) { try await task.value }
        #expect(t.calls.isEmpty)
    }

    @Test func hotSkipsOrdinaryFailuresAndThrowsWhenAllFail() async throws {
        let t = FakeTransport()
        let paths = try hotPaths(.h6)
        setUp(t, paths: paths) { _ in [item(1)] }
        t.errors[paths[0]] = SiteError.http(404)
        _ = try await SiteClient(transport: t).hot(range: .h6)
        #expect(t.calls.count == 5)

        let t2 = FakeTransport()
        for p in paths { t2.errors[p] = SiteError.http(404) }
        await #expect(throws: SiteError.http(404)) { try await SiteClient(transport: t2).hot(range: .h6) }
    }

    @Test func lotteryMergesAndFallsBackToHome() async throws {
        let search = try SiteClient.searchPath(query: "抽奖", sort: .reply, page: 1)
        let home = try SiteClient.feedPath(category: "all", sort: .reply, page: 1)
        let t = FakeTransport()
        t.feedMaxPage = 7
        setUp(t, paths: [search, home]) { p in
            p == search ? [item(1, "抽奖送鸡"), item(2, "如何抽奖")] : [item(3, "【福利】送号"), item(4, "日常")]
        }
        let page = try await SiteClient(transport: t).lottery(sort: .reply, page: 1)
        #expect(Set(page.items.map(\.postId)) == [1, 3] && page.maxPage == 7)

        // 搜索失败：只用全站页，不翻页
        let t2 = FakeTransport()
        t2.feedMaxPage = 7
        setUp(t2, paths: [home]) { _ in [item(3, "【福利】送号")] }
        t2.errors[search] = SiteError.notLoggedIn
        let fallback = try await SiteClient(transport: t2).lottery(sort: .reply, page: 1)
        #expect(fallback.items.map(\.postId) == [3] && fallback.maxPage == 1)

        // 都失败：抛搜索的错
        t2.errors[home] = SiteError.http(500)
        await #expect(throws: SiteError.notLoggedIn) { try await SiteClient(transport: t2).lottery(sort: .reply, page: 1) }

        // 第 2 页只搜，不再取全站
        let t3 = FakeTransport()
        _ = try await SiteClient(transport: t3).lottery(sort: .reply, page: 2)
        #expect(t3.calls.map(\.path) == [try SiteClient.searchPath(query: "抽奖", sort: .reply, page: 2)])
    }

    @Test func perEntryTTL() async throws {
        let clock = Clock()
        let cache = ResponseCache(ttl: 45, now: { clock.date })
        var loads = 0
        let load: @MainActor () async throws -> Int = { loads += 1; return loads }
        #expect(try await cache.value("long", ttl: 120, load: load) == 1)
        #expect(try await cache.value("short", load: load) == 2)
        clock.advance(100)
        #expect(try await cache.value("long", ttl: 120, load: load) == 1)
        #expect(try await cache.value("short", load: load) == 3)
    }
}

/// FeedModel 的热门 / 抽奖路由和过滤
@MainActor
@Suite struct HotLotteryFeedTests {
    let defaults = UserDefaults(suiteName: "HotLotteryFeedTests-\(UUID().uuidString)")!

    private func settle(_ model: FeedModel) async {
        await yieldUntil { model.phase != .loading && model.phase != .loadingMore }
    }

    @Test func routesHotAndLotteryButSearchWins() async {
        let src = FakeFeedSource()
        let model = FeedModel(source: src, defaults: defaults)
        model.select(category: FeedModel.hotChannel)
        await yieldUntil { src.waiting == 1 }
        #expect(src.requests.last?.category == "hot:24h" && model.isHot)
        src.complete(ids: [1, 2])
        await settle(model)

        model.setHotRange(.d7)
        await yieldUntil { src.waiting == 1 }
        #expect(src.requests.last?.category == "hot:7d")
        #expect(defaults.string(forKey: FeedModel.hotRangeKey) == "7d")
        src.complete(ids: [1])
        await settle(model)

        model.search("vps")
        await yieldUntil { src.waiting == 1 }
        #expect(src.requests.last?.category == FeedModel.hotChannel && src.queries.last == "vps" && !model.isHot)
        src.complete(ids: [1])
        await settle(model)

        model.select(category: FeedModel.lotteryChannel)
        await yieldUntil { src.waiting == 1 }
        #expect(src.requests.last == .init(category: "lottery", sort: model.sort, page: 1, force: false))
        src.complete(ids: [1])
        await settle(model)
    }

    @Test func lotteryStatusFilterAndEmptyPagePaging() async {
        let src = FakeFeedSource()
        let model = FeedModel(source: src, defaults: defaults)
        model.select(category: FeedModel.lotteryChannel)
        await yieldUntil { src.waiting == 1 }
        src.complete(items: [item(1, "抽奖送鸡"), item(2, "抽奖送鸡 已开奖"), item(3, "抽奖", locked: true)], maxPage: 3)
        await settle(model)
        #expect(model.visibleItems(keeping: nil).map(\.postId) == [1])
        model.lotteryStatus = .ended
        #expect(model.visibleItems(keeping: nil).map(\.postId) == [2, 3])
        model.lotteryStatus = .all
        #expect(!model.isFiltering)
        model.hideSold = true
        #expect(!model.isFiltering)                           // 藏已出在抽奖里不生效

        // 整页为空也能接着翻
        model.refresh()
        await yieldUntil { src.waiting == 1 }
        src.complete(items: [], maxPage: 3)
        await settle(model)
        model.loadMore()
        await yieldUntil { src.waiting == 1 }
        #expect(src.requests.last?.page == 2)
        src.complete(items: [], maxPage: 3)
        await settle(model)
    }

    @Test func clearSearchDoesNotLoad() async {
        let src = FakeFeedSource()
        let model = FeedModel(source: src, defaults: defaults)
        model.select(category: FeedModel.hotChannel)
        await yieldUntil { src.waiting == 1 }
        src.complete(ids: [1])
        await settle(model)
        model.search("vps")
        await yieldUntil { src.waiting == 1 }
        src.complete(ids: [2])
        await settle(model)
        model.stop()
        model.clearSearch()
        await yieldUntil { false }
        #expect(model.query == nil && src.requests.count == 2 && src.waiting == 0)
    }

    @Test func stopCancelsInflightLoad() async {
        let src = FakeFeedSource()
        let model = FeedModel(source: src, defaults: defaults)
        model.select(category: FeedModel.hotChannel)
        await yieldUntil { src.waiting == 1 }
        model.stop()
        #expect(model.phase == .idle)
        src.complete(ids: [1, 2])                             // 迟到的结果丢弃
        await yieldUntil { false }
        #expect(model.items.isEmpty)
    }
}
