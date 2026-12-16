import Testing
import Foundation
import WebKit
@testable import NodeDesk

/// 楼层徽标（等级 · 注册天数）和管理记录入口
@MainActor
@Suite struct UserBadgeTests {
    private func comment(_ id: Int, uid: Int, floor: Int, blocked: Bool = false) -> NodeDesk.Comment {
        NodeDesk.Comment(commentId: id, floor: floor, pinned: false, hot: false,
                         poster: Poster(uid: uid, name: "u\(uid)", avatar: "/avatar/\(uid).png", isOp: false, isMe: false),
                         createdISO: nil, createdText: "", markdown: "", html: "<p>x</p>", upvotes: 0, likes: 0, blocked: blocked)
    }

    private func open(_ src: FakePostSource, _ model: ReaderModel, _ comments: [NodeDesk.Comment], postId: Int = 5) async {
        model.open(postId: postId)
        await yieldUntil { src.waiting == 1 }
        src.complete(postPage(postId, page: 1, pageCount: 1, comments: comments))
        await yieldUntil { model.phase == .ready }
    }

    @Test func oneRequestAtATimeAndOnePublish() async {
        let src = FakePostSource()
        let gate = Gate()
        src.badgeGate = gate
        let model = ReaderModel(source: src)
        var publishes = 0
        let sub = model.$userBadges.dropFirst().sink { _ in publishes += 1 }
        defer { sub.cancel() }
        await open(src, model, [comment(1, uid: 10, floor: 0), comment(2, uid: 11, floor: 1), comment(3, uid: 10, floor: 2),
                                comment(4, uid: 12, floor: 3, blocked: true), comment(5, uid: 0, floor: 4), comment(6, uid: 13, floor: 5)])
        for _ in 0..<3 {
            await yieldUntil { gate.waiting == 1 }
            #expect(model.userBadges.isEmpty)                  // 攒齐才写
            gate.openNext()
        }
        await yieldUntil { model.userBadges.count == 3 }
        #expect(src.badgeCalls == [10, 11, 13])                // 去重、跳过屏蔽和无效 uid
        #expect(src.badgeMaxInFlight == 1 && publishes == 1)
        let doc = model.document()!
        #expect(doc.floors[0].rank == 3 && doc.floors[0].joinDays != nil)
        #expect(doc.floors[3].rank == nil)                     // 屏蔽楼层不取
    }

    @Test func failuresRetryOnRefreshAndRateLimitStops() async {
        let src = FakePostSource()
        src.badgeErrors = [10: SiteError.http(500), 11: SiteError.rateLimited(30)]
        let model = ReaderModel(source: src)
        await open(src, model, [comment(1, uid: 10, floor: 0), comment(2, uid: 11, floor: 1), comment(3, uid: 12, floor: 2)])
        await model.badgeTail?.value
        #expect(src.badgeCalls == [10, 11])                    // 限流：这一批停下，12 不取
        #expect(model.badgeFailed == [10] && !model.badgeTried.contains(11) && !model.badgeTried.contains(12))
        #expect(model.badgePausedUntil != nil)                 // 暂停一会儿，翻页也不再取
        model.loadBadges(in: [comment(3, uid: 12, floor: 2)])
        #expect(model.badgeBatches.isEmpty)
        src.badgeErrors = [:]
        model.refresh()
        await yieldUntil { src.waiting == 1 }
        src.complete(postPage(5, page: 1, pageCount: 1, comments: [comment(1, uid: 10, floor: 0), comment(2, uid: 11, floor: 1),
                                                                    comment(3, uid: 12, floor: 2)]))
        await yieldUntil { model.userBadges.count == 3 }
        #expect(src.badgeCalls == [10, 11, 10, 11, 12])        // 失败的和没取到的都再取一次
    }

    @Test func queuedBatchStopsWhenEarlierBatchHitsRateLimit() async {
        let src = FakePostSource()
        let gate = Gate()
        src.badgeGate = gate
        src.badgeErrors = [10: SiteError.rateLimited(30)]
        let model = ReaderModel(source: src)
        model.loadBadges(in: [comment(1, uid: 10, floor: 0)])
        model.loadBadges(in: [comment(2, uid: 11, floor: 1), comment(3, uid: 12, floor: 2)])   // 第二批排队
        await yieldUntil { gate.waiting == 1 }
        gate.openNext()                                        // 第一批：限流
        await model.badgeTail?.value
        #expect(src.badgeCalls == [10])                        // 排队的第二批也不发
        #expect(model.isBadgePaused && model.badgeTried.isEmpty && model.badgeBatches.isEmpty)
    }

    @Test func switchingPostKeepsResultsButResetDropsLateOnes() async {
        let src = FakePostSource()
        let gate = Gate()
        src.badgeGate = gate
        let model = ReaderModel(source: src)
        await open(src, model, [comment(1, uid: 10, floor: 0), comment(2, uid: 11, floor: 1)])
        await yieldUntil { gate.waiting == 1 }
        gate.openNext()                                        // 10 取到了
        await yieldUntil { gate.waiting == 1 }
        await open(src, model, [comment(1, uid: 20, floor: 0)], postId: 6)   // 换帖：停止这一批
        #expect(!model.badgeTried.contains(11))                // 没取到的立即放回
        #expect(gate.waiting == 1 && src.badgeCalls == [10, 11])   // 新批次等旧的结束，不并发
        gate.openNext(CancellationError())
        await yieldUntil { model.userBadges[10] != nil }
        #expect(model.userBadges[11] == nil)
        await yieldUntil { gate.waiting == 1 }                 // 新帖的 20
        #expect(src.badgeCalls == [10, 11, 20] && src.badgeMaxInFlight == 1)
        model.reset()                                          // 退出：在途结果作废
        gate.openNext()
        await model.badgeTail?.value
        #expect(model.userBadges.isEmpty && model.badgeTried.isEmpty && model.badgeFailed.isEmpty)
    }

    @Test func joinDaysNeverNegative() {
        let now = Date(timeIntervalSince1970: 100 * 86_400 + 5)
        #expect(UserBadge(rank: 4, joinedAt: Date(timeIntervalSince1970: 0)).joinDays(now: now) == 100)
        #expect(UserBadge(rank: 4, joinedAt: now.addingTimeInterval(86_400 * 3)).joinDays(now: now) == 0)
        #expect(UserBadge(rank: 4, joinedAt: nil).joinDays(now: now) == nil)
    }

    @Test func floorHeaderShowsBadgeAndRulingLink() {
        func floor(_ n: Int, name: String = "a", rank: Int? = nil, days: Int? = nil, canVote: Bool = true) -> ReaderFloor {
            ReaderFloor(floor: n, page: 1, uid: 9, name: name, avatarPath: "/a.png", isOp: false, timeText: "", html: "<p>x</p>",
                        canVote: canVote, rank: rank, joinDays: days)
        }
        let doc = ReaderDocument(postId: 1, title: "t", categoryName: "c", opUid: 9, floors: [
            floor(0, rank: 4, days: 601), floor(1, name: "blocked", rank: 2, days: 3), floor(2, rank: 5, canVote: false), floor(3)])
        var options = ReaderHTML.Options()
        options.isBlocked = { $0 == "blocked" }
        let html = ReaderHTML.document(doc, dark: false, opOnly: false, options: options)
        #expect(html.contains("<span class=\"lv-badge\"><span class=\"lv\">Lv4</span><span class=\"days\">601天</span></span>"))
        #expect(html.contains("nodedesk://ruling?floor=0") && html.contains("nodedesk://ruling?floor=3"))
        #expect(!html.contains("nodedesk://ruling?floor=1") && !html.contains("Lv2"))   // 用户屏蔽的楼层
        #expect(!html.contains("nodedesk://ruling?floor=2") && !html.contains("Lv5"))   // 站点屏蔽的楼层
        func decide(_ s: String) -> ReaderNavigationPolicy.Decision {
            ReaderNavigationPolicy.decide(type: .linkActivated, isMainFrame: true, url: URL(string: s)!, isInitialLoad: false, floors: [3])
        }
        #expect(decide("nodedesk://ruling?floor=3") == .action(.ruling(floor: 3)))
        #expect(decide("nodedesk://ruling?floor=4") == .cancel)
    }

    @Test func untrustedRulingFieldsAreClamped() throws {
        let rows: [Any] = [
            ["id": 7, "target_member_id": -1, "target_member_name": String(repeating: "名", count: 200), "admin_member_id": "9999999999999",
             "post_id": 0, "floor_index": 999_999, "request": String(repeating: "x", count: 5000)],
            ["id": 0], ["id": "abc"], "junk",
        ]
        let records = SiteClient.parseRulingRecords(rows + [["id": 7, "target_member_name": "dup"]])
        let r = try #require(records.first)
        #expect(records.count == 1)                            // 非法和重复 id 丢掉
        #expect(r.targetUid == 0 && r.targetName.count == 64 && r.adminUid == 0 && r.adminName == "UID 0")
        #expect(r.postId == 0 && r.floor == 0 && r.request.count == 5000)
        let label = try #require(Ruling.actions(r.request, categoryName: { $0 }).first)
        #expect(label.count == Ruling.labelLimit + 1)          // 显示时截断
        // 官方记录里很长的 request（长理由）照样能解析，不被截坏
        let reason = String(repeating: "长", count: 3000)
        let long = "{\"coin\":{\"reason\":\"\(reason)\",\"coin_diff\":-5},\"suspend\":{\"status\":1,\"value\":\"3\"}}"
        let official = SiteClient.parseRulingRecords([["id": 1, "request": long]])
        #expect(official.first?.request == long)
        #expect(Ruling.actions(long, categoryName: { $0 }).last == "禁言 3 天")
        let big = Data(#"{"success":true,"data":[],"pad":"\#(String(repeating: "x", count: 1_000_001))"}"#.utf8)
        #expect(throws: RulingIndexClient.Failure(message: "管理记录服务返回的内容过大")) { try RulingIndexClient.decode(big, status: 200) }
        for body in [#"{"success":true}"#, #"{"success":true,"data":null}"#, #"{"success":true,"data":[{"id":0},"x"]}"#] {
            #expect(throws: RulingIndexClient.Failure(message: "管理记录服务返回格式异常")) {   // 不能当「没有记录」
                try RulingIndexClient.decode(Data(body.utf8), status: 200)
            }
        }
        let many = Data(("{\"success\":true,\"exactCount\":-5,\"totalPages\":99999,\"data\":[" + (1...30).map { "{\"id\":\($0)}" }.joined(separator: ",") + "]}").utf8)
        let page = try RulingIndexClient.decode(many, status: 200)
        #expect(page.records.count == 20 && page.exactCount == 0 && page.totalPages == 1000 && page.indexTotal == nil)
    }
}

/// 管理记录弹窗：页签 / 翻页、取消上一个请求、429 冷却、60 秒缓存（共用 CountingStub，串行）
@MainActor
@Suite(.serialized) struct RulingLookupTests {
    private func page(_ exact: Int = 1, pages: Int = 3) -> RulingIndexClient.Page {
        RulingIndexClient.Page(records: [], exactCount: exact, relatedCount: 2, totalPages: pages, indexTotal: 10,
                               indexComplete: true, coveragePct: 100)
    }

    @Test func tabsPagesAndStaleResults() async {
        let gate = Gate()
        var calls: [(RulingIndexClient.Mode, Int, Bool)] = []
        let model = RulingLookupModel(uid: 7, name: "n") { uid, mode, p, force in
            calls.append((mode, p, force))
            try await gate.wait()
            return RulingIndexClient.Page(records: [], exactCount: p, relatedCount: 2, totalPages: 3, indexTotal: 10,
                                          indexComplete: true, coveragePct: 100)
        }
        model.load()
        await yieldUntil { gate.waiting == 1 }
        gate.openNext()
        await yieldUntil { model.last != nil }
        model.go(to: 2)
        await yieldUntil { gate.waiting == 1 }
        let stale = model.loadTask
        model.select(.related)                                 // 第 2 页还没回来就切页签
        await yieldUntil { gate.waiting == 2 }
        gate.openNext()                                        // 旧的第 2 页回来：丢弃
        await stale?.value                                     // 旧请求处理完了
        #expect(model.state == .loading && model.last?.exactCount == 1)
        gate.openNext()
        await yieldUntil { model.state != .loading }
        #expect(calls.map(\.0) == [.exact, .exact, .related] && calls.map(\.1) == [1, 2, 1])
        model.go(to: 9)                                        // 越界不发
        #expect(calls.count == 3)
    }

    @Test func shrinkingPageCountGoesBackToLastPage() async {
        var calls: [Int] = []
        let model = RulingLookupModel(uid: 7, name: "n") { _, _, p, _ in
            calls.append(p)
            // 前两次 3 页；第 3 次起（刷新时）索引调整，只剩 1 页
            return RulingIndexClient.Page(records: [], exactCount: 5, relatedCount: 0, totalPages: calls.count <= 2 ? 3 : 1, indexTotal: nil,
                                          indexComplete: true, coveragePct: 100)
        }
        model.load()
        await yieldUntil { model.last != nil }
        model.go(to: 3)
        await yieldUntil { calls.count == 2 && !model.isLoading }
        model.load(force: true)
        await yieldUntil { calls.count == 4 && !model.isLoading }
        #expect(calls == [1, 3, 3, 1] && model.page == 1)
        #expect(model.count(in: model.last!) == 5)             // 计数 > 0 时空页不显示「未发现」
    }

    @Test func rateLimitCoolsDown() async {
        var calls = 0
        let model = RulingLookupModel(uid: 7, name: "n") { _, _, _, _ in
            calls += 1
            throw RulingIndexClient.Failure(message: "查询过于频繁，请稍后再试", isRateLimited: true)
        }
        model.load()
        await yieldUntil { model.isCoolingDown }
        #expect(model.state == .failed("查询过于频繁，请稍后再试"))
        model.load(force: true)
        model.go(to: 2)
        model.select(.related)
        #expect(calls == 1 && model.mode == .exact)            // 冷却中刷新、翻页、切页签都不发
        model.cancel()
    }

    @Test func serviceCoolsDownGloballyAfter429() async throws {
        StubCounter.count = 0
        StubCounter.status = 429
        StubCounter.retryAfter = "30"
        defer { StubCounter.status = 200; StubCounter.retryAfter = nil }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [CountingStub.self]
        let service = RulingIndexService(client: RulingIndexClient(configuration: config))
        var now = Date(timeIntervalSince1970: 0)
        service.now = { now }
        await #expect(throws: RulingIndexClient.Failure(message: "查询过于频繁，请稍后再试", isRateLimited: true, retryAfter: 30)) {
            _ = try await service.page(uid: 1, mode: .exact, page: 1)
        }
        StubCounter.status = 200
        now += 10                                              // 另一个用户、另一个弹窗也不发
        await #expect(throws: RulingIndexClient.Failure.self) { _ = try await service.page(uid: 2, mode: .related, page: 1, force: true) }
        #expect(StubCounter.count == 1)
        now += 21
        _ = try await service.page(uid: 2, mode: .exact, page: 1)
        #expect(StubCounter.count == 2)
    }

    @Test func serviceCachesSixtySeconds() async throws {
        StubCounter.count = 0
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [CountingStub.self]
        let service = RulingIndexService(client: RulingIndexClient(configuration: config))
        var now = Date(timeIntervalSince1970: 0)
        service.now = { now }
        _ = try await service.page(uid: 1, mode: .exact, page: 1)
        _ = try await service.page(uid: 1, mode: .exact, page: 1)
        #expect(StubCounter.count == 1)
        _ = try await service.page(uid: 1, mode: .exact, page: 1, force: true)
        now += 61
        _ = try await service.page(uid: 1, mode: .exact, page: 1)
        #expect(StubCounter.count == 3)
    }
}

/// 只给缓存测试用的计数桩（不和共享的 StubProtocol 抢状态）
/// URLProtocol 在别的线程回调：读写都加锁
enum StubCounter {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var _count = 0
    nonisolated(unsafe) private static var _status = 200
    nonisolated(unsafe) private static var _retryAfter: String?
    static var count: Int { get { lock.withLock { _count } } set { lock.withLock { _count = newValue } } }
    static var status: Int { get { lock.withLock { _status } } set { lock.withLock { _status = newValue } } }
    static var retryAfter: String? { get { lock.withLock { _retryAfter } } set { lock.withLock { _retryAfter = newValue } } }
}
final class CountingStub: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        StubCounter.count += 1
        let response = HTTPURLResponse(url: request.url!, statusCode: StubCounter.status, httpVersion: "HTTP/1.1",
                                       headerFields: StubCounter.retryAfter.map { ["Retry-After": $0] })!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(#"{"success":true,"data":[]}"#.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
