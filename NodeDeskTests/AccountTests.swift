import Testing
import Foundation
@testable import NodeDesk

/// 签到请求挂起，由测试决定什么时候、以什么结果完成
@MainActor
final class FakeAccountSource: AccountSource {
    var checkIns: [(random: Bool, uid: Int)] = []
    private var pending: [CheckedContinuation<CheckInOutcome, Error>] = []
    var progressResult = TodayProgress(postBonus: 1, maxPostBonus: 3, commentBonus: 0, maxCommentBonus: 10,
                                       freeLikeUsed: 2, maxFreeLike: 5)
    var progressGate: Gate?

    func checkIn(random: Bool, uid: Int) async throws -> CheckInOutcome {
        checkIns.append((random, uid))
        return try await withCheckedThrowingContinuation { pending.append($0) }
    }

    var waiting: Int { pending.count }
    func finish(_ result: Result<CheckInOutcome, Error>) { pending.removeFirst().resume(with: result) }

    func todayProgress() async throws -> TodayProgress {
        try await progressGate?.wait()
        return progressResult
    }

    var creditError: Error?
    var creditPages: [Int] = []
    func credit(page: Int) async throws -> [LedgerEntry] {
        creditPages.append(page)
        if let creditError { throw creditError }
        return []
    }
    func stardust(uid: Int) async throws -> [LedgerEntry] { [] }
    func fans(_ list: FanList) async throws -> [FanMember] { [] }
}

@MainActor
@Suite struct AccountTests {
    let defaults = UserDefaults(suiteName: "AccountTests-\(UUID().uuidString)")!

    private func raw(_ text: String, status: Int = 200) -> HTTPRaw {
        HTTPRaw(status: status, retryAfter: nil, challenge: false, loginRequired: false, text: text)
    }

    // MARK: - 请求层

    @Test func nonSuccessStatusCarriesSiteMessage() {
        #expect(raw(#"{"success":false,"message":"今天已签到"}"#, status: 500).siteMessage == "今天已签到")
        #expect(raw(#"{"success":true,"message":"x"}"#, status: 500).siteMessage == nil)
        #expect(raw("<html>oops</html>", status: 502).siteMessage == nil)
        #expect(raw(#"{"success":false,"message":"  "}"#, status: 500).siteMessage == nil)
    }

    // MARK: - 签到接口

    @Test func alreadyCheckedInMessages() {
        for m in ["今天已签到", "您已经签到过了", "请勿重复签到", "重复签到"] { #expect(SiteClient.isAlreadyCheckedIn(m), "\(m)") }
        for m in ["今天尚未签到", "签到失败，请稍后重试", "已签到失败", "USER NOT FOUND", "网络错误，请检查连接",
                  "操作过于频繁，请勿重复提交"] {
            #expect(!SiteClient.isAlreadyCheckedIn(m), "\(m)")
        }
    }

    @Test func checkInSuccessPostsAndInvalidatesProfile() async throws {
        let t = FakeTransport()
        let client = SiteClient(transport: t)
        t.responses["/api/account/getInfo/7"] = #"{"success":true,"detail":{"member_id":7,"member_name":"me","coin":10}}"#
        _ = try await client.userInfo(uid: 7)
        t.responses["/api/attendance?random=true"] = #"{"success":true,"message":"ok","gain":"7","current":17}"#

        #expect(try await client.checkIn(random: true, uid: 7) == .done(gain: 7, current: 17))
        let call = try #require(t.calls.last)
        #expect(call.method == "POST" && call.path == "/api/attendance?random=true" && call.csrf?.count == 16)

        _ = try await client.userInfo(uid: 7)
        #expect(t.calls.filter { $0.path == "/api/account/getInfo/7" }.count == 2)
    }

    @Test func checkInAlreadyDoneInBodyOrStatus() async throws {
        let t = FakeTransport()
        let client = SiteClient(transport: t)
        t.responses["/api/attendance?random=false"] = #"{"success":false,"message":"今天已签到"}"#
        #expect(try await client.checkIn(random: false, uid: 7) == .alreadyDone)

        t.errors["/api/attendance?random=false"] = SiteError.network("请勿重复签到")
        #expect(try await client.checkIn(random: false, uid: 7) == .alreadyDone)
    }

    @Test func checkInRealFailureThrows() async {
        let t = FakeTransport()
        let client = SiteClient(transport: t)
        t.responses["/api/attendance?random=true"] = #"{"success":false,"message":"签到失败，请稍后重试"}"#
        await #expect(throws: SiteError.network("签到失败，请稍后重试")) { try await client.checkIn(random: true, uid: 7) }

        t.errors["/api/attendance?random=true"] = SiteError.http(500)
        await #expect(throws: SiteError.http(500)) { try await client.checkIn(random: true, uid: 7) }
        await #expect(throws: SiteError.badPath) { try await client.checkIn(random: true, uid: 0) }
    }

    // MARK: - 读接口解析

    @Test func lenientEnvelope() throws {
        #expect(try SiteClient.decodeLenient(#"{"data":[]}"#)["data"] != nil)
        #expect(throws: SiteError.network("USER NOT FOUND")) {
            try SiteClient.decodeLenient(#"{"success":false,"message":"USER NOT FOUND"}"#)
        }
        #expect(throws: SiteError.structureChanged) { try SiteClient.decodeLenient("[1,2]") }
    }

    @Test func creditRowsDecodeLooselyAndSkipBadRows() async throws {
        let t = FakeTransport()
        t.responses["/api/account/credit/page-2"] = #"""
        {"success":true,"data":[[5,1613,"签到收益","2026-12-15T01:00:00.000Z"],["-3","1610","投喂",null],["x",1,"bad"],[1,2],"junk"]}
        """#
        let rows = try await SiteClient(transport: t).credit(page: 2)
        #expect(rows.map(\.delta) == [5, -3])
        #expect(rows[0] == LedgerEntry(id: 0, delta: 5, balance: 1613, reason: "签到收益", createdAt: "2026-12-15T01:00:00.000Z"))
        #expect(rows[1].balance == 1610 && rows[1].createdAt == nil)
    }

    @Test func looseIntRejectsNonFiniteAndHuge() {
        for bad: Any in ["NaN", "inf", "1e100", "-1e300", "abc", "", NSNumber(value: Double.nan), NSNumber(value: 1e100), true] {
            #expect(SiteClient.looseInt(bad) == nil, "\(bad)")
        }
        #expect(SiteClient.looseInt("+5") == 5 && SiteClient.looseInt(" -3 ") == -3 && SiteClient.looseInt("2.9") == 2)
        #expect(SiteClient.looseInt(NSNumber(value: 7.5)) == 7 && SiteClient.looseInt(NSNumber(value: 12)) == 12)
        #expect(SiteClient.parseCredit(["data": [["NaN", 1, "坏数据"], [1, "1e100", "余额坏了"]]]).map(\.balance) == [nil])
    }

    @Test func stardustAcceptsAlternateFieldNames() {
        let a = SiteClient.parseStardust(["records": [["diff": 2, "result": 47, "type": "upvote", "created_at": "t"]]])
        #expect(a == [LedgerEntry(id: 0, delta: 2, balance: 47, reason: "点赞", createdAt: "t")])
        let b = SiteClient.parseStardust(["list": [["amount": "-1", "balance": 46, "memo": "转给朋友"], ["type": "x"]]])
        #expect(b == [LedgerEntry(id: 0, delta: -1, balance: 46, reason: "转给朋友", createdAt: nil)])
    }

    @Test func fansParse() {
        let list = SiteClient.parseFans(["memberList": [["member_id": 3, "member_name": "a", "rank": 2, "coin": "120"],
                                                       ["member_id": 0, "member_name": "bad"], ["member_name": "no id"]]])
        #expect(list == [FanMember(uid: 3, name: "a", rank: 2, coin: 120)])
        #expect(SiteClient.parseFans(["data": [["member_id": "9"]]]).map(\.name) == ["#9"])
    }

    @Test func todayProgressPath() async throws {
        let t = FakeTransport()
        t.responses["/api/progress/today"] = #"{"success":true,"postBonusCount":1,"maxPostBonusCount":"3","freeLikeUsed":0,"maxFreeLike":5}"#
        let p = try await SiteClient(transport: t).todayProgress()
        #expect(p.postBonus == 1 && p.maxPostBonus == 3 && p.commentBonus == nil && p.maxFreeLike == 5)
    }

    // MARK: - 等级

    @Test func levelProgress() {
        let l4 = LevelProgress(coin: 1608)
        #expect(l4.level == 4 && l4.nextThreshold == 2500 && l4.remaining(coin: 1608) == 892)
        #expect(abs(l4.fraction - 8.0 / 900) < 1e-9)
        #expect(LevelProgress(coin: 0).level == 0 && LevelProgress(coin: 100).level == 1)
        #expect(LevelProgress(coin: 2500).level == 5)
        for coin in [3600, 6400, 8512] {
            let l = LevelProgress(coin: coin)
            #expect(l.level == 6 && l.nextThreshold == nil && l.fraction == 1 && l.remaining(coin: coin) == nil)
        }
        #expect(LevelProgress(coin: -5).level == 0)
    }

    // MARK: - 签到日期（北京时间）

    @Test func checkInDayUsesBeijingTime() {
        let store = CheckInStore(defaults: defaults)
        let beforeMidnight = Date(timeIntervalSince1970: 1_765_814_399)   // 2025-12-15 15:59:59 UTC = 23:59:59 北京
        store.markDone(uid: 1, now: beforeMidnight)
        #expect(store.isDone(uid: 1, now: beforeMidnight))
        #expect(!store.isDone(uid: 1, now: beforeMidnight + 1))           // 北京时间 0 点
        #expect(!store.isDone(uid: 2, now: beforeMidnight))
    }

    // MARK: - 签到编排

    @Test func doubleClickSubmitsOnce() async {
        let src = FakeAccountSource()
        let model = AccountModel(source: src, defaults: defaults)
        var refreshed = 0
        model.onCheckedIn = { refreshed += 1 }
        model.checkIn(random: true, uid: 7)
        model.checkIn(random: false, uid: 7)
        await yieldUntil { src.waiting == 1 }
        #expect(src.checkIns.count == 1 && model.isCheckingIn)

        src.finish(.success(.done(gain: 6, current: 20)))
        await yieldUntil { !model.isCheckingIn }
        #expect(model.checkInMessage == "签到成功，获得 6 个鸡腿")
        #expect(model.isCheckedInToday(uid: 7) && refreshed == 1)
    }

    @Test func failureAllowsRetryAndDoesNotMarkDone() async {
        let src = FakeAccountSource()
        let model = AccountModel(source: src, defaults: defaults)
        model.checkIn(random: true, uid: 7)
        await yieldUntil { src.waiting == 1 }
        src.finish(.failure(SiteError.rateLimited(3)))
        await yieldUntil { !model.isCheckingIn }
        #expect(model.checkInMessage == "签到失败：请求太频繁，请稍后再试")
        #expect(!model.isCheckedInToday(uid: 7))

        model.checkIn(random: true, uid: 7)
        await yieldUntil { src.waiting == 1 }
        #expect(src.checkIns.count == 2)
        src.finish(.success(.alreadyDone))
        await yieldUntil { !model.isCheckingIn }
        #expect(model.checkInMessage == "今天已经签到过了" && model.isCheckedInToday(uid: 7))
    }

    @Test func resetDropsStaleCheckIn() async {
        let src = FakeAccountSource()
        let model = AccountModel(source: src, defaults: defaults)
        var refreshed = 0
        model.onCheckedIn = { refreshed += 1 }
        model.checkIn(random: true, uid: 7)
        await yieldUntil { src.waiting == 1 }
        model.reset()                                  // 请求还没回来就换了账号
        #expect(!model.isCheckingIn)

        model.checkIn(random: false, uid: 8)           // 新账号可以立刻签到
        await yieldUntil { src.waiting == 2 }
        src.finish(.success(.done(gain: 9, current: 1)))   // 旧账号的结果晚到
        for _ in 0..<20 { await Task.yield() }
        #expect(model.checkInMessage == nil && model.isCheckingIn)
        #expect(!model.isCheckedInToday(uid: 7) && refreshed == 0)

        src.finish(.success(.done(gain: nil, current: nil)))
        await yieldUntil { !model.isCheckingIn }
        #expect(model.checkInMessage == "签到成功" && model.isCheckedInToday(uid: 8) && refreshed == 1)
    }

    @Test func resetBeforeTaskStartsSendsNothing() async {
        let src = FakeAccountSource()
        let model = AccountModel(source: src, defaults: defaults)
        model.checkIn(random: true, uid: 7)
        model.reset()
        for _ in 0..<20 { await Task.yield() }
        #expect(src.checkIns.isEmpty && !model.isCheckingIn && model.checkInMessage == nil)
    }

    @Test func failedPageCanGoBack() async {
        let src = FakeAccountSource()
        src.creditError = SiteError.http(500)
        let model = AccountModel(source: src, defaults: defaults)
        model.open(uid: 7, tab: .credit)
        model.setCreditPage(2)
        await yieldUntil { model.error != nil }
        #expect(model.creditPage == 2)
        src.creditError = nil
        model.setCreditPage(1)
        await yieldUntil { !model.isLoading }
        #expect(model.creditPage == 1 && model.error == nil && src.creditPages.last == 1)
    }

    @Test func checkInSpanningMidnightMarksSubmitDay() async {
        let src = FakeAccountSource()
        var clock = Date(timeIntervalSince1970: 1_765_814_399)   // 北京时间 23:59:59 提交
        let model = AccountModel(source: src, defaults: defaults, now: { clock })
        model.checkIn(random: true, uid: 7)
        await yieldUntil { src.waiting == 1 }
        clock += 2                                                 // 零点后才返回
        src.finish(.success(.done(gain: 3, current: 10)))
        await yieldUntil { !model.isCheckingIn }
        #expect(!model.isCheckedInToday(uid: 7))                   // 新的一天还能签
        clock -= 2
        #expect(model.isCheckedInToday(uid: 7))
    }

    // MARK: - 账户页

    @Test func staleLoadIsDropped() async {
        let src = FakeAccountSource()
        let gate = Gate()
        src.progressGate = gate
        let model = AccountModel(source: src, defaults: defaults)
        model.open(uid: 7, tab: .progress)
        await yieldUntil { gate.waiting == 1 }
        model.close()
        gate.openNext()
        for _ in 0..<20 { await Task.yield() }
        #expect(model.progress == nil && !model.isLoading)

        src.progressGate = nil
        model.load()
        await yieldUntil { model.progress != nil }
        #expect(model.progress?.maxFreeLike == 5)
        model.reset()
        #expect(model.progress == nil && model.uid == nil)
    }
}
