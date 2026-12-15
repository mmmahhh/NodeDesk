import Testing
import Foundation
@testable import NodeDesk

@MainActor
final class FakeCommunitySource: CommunitySource {
    var rulingCalls: [Int] = []
    var rulingResult: Result<RulingPage, Error> = .success(RulingPage(records: [], totalPages: 1))
    private var pendingRulings: [CheckedContinuation<RulingPage, Error>] = []
    var suspendRulings = false

    func rulings(page: Int) async throws -> RulingPage {
        rulingCalls.append(page)
        if suspendRulings { return try await withCheckedThrowingContinuation { pendingRulings.append($0) } }
        return try rulingResult.get()
    }

    func resumeRuling(_ page: RulingPage) { pendingRulings.removeFirst().resume(returning: page) }
    var waiting: Int { pendingRulings.count }

    func links(_ kind: LinkPage, force: Bool) async throws -> [SiteLink] {
        [SiteLink(name: kind.rawValue, href: "/x", uid: nil)]
    }

    var findCalls: [String] = []
    func findUsers(name: String) async throws -> [FanMember] {
        findCalls.append(name)
        return [FanMember(uid: 7, name: name, rank: 2, coin: 10)]
    }
}

private func record(_ id: Int) -> RulingRecord {
    RulingRecord(id: id, targetUid: 1, targetName: "u", adminUid: 2, adminName: "a", postId: 3, floor: 0, request: "{}", createdAt: nil)
}

@MainActor
@Suite struct CommunityTests {
    // MARK: 管理记录

    @Test func parseRulingsPage() throws {
        let json = """
        {"success":true,"total":45,"data":[
          {"id":9,"target_member_id":"5","target_member_name":"bob","admin_member_id":1,"admin_member_name":"mod",
           "post_id":100,"floor_index":23,"request":"{\\"coin\\":{\\"reason\\":\\"灌水\\",\\"coin_diff\\":-5}}","created_at":"2026-12-01T10:00:00.000Z"},
          {"id":10,"request":{"pinComment":{"status":1}}},
          {"oops":1}
        ]}
        """
        let o = try SiteClient.decodeLenient(json)
        let page = SiteClient.parseRulings(o)
        #expect(page.totalPages == 3)
        #expect(page.records.map(\.id) == [9, 10])
        let r = page.records[0]
        #expect(r.targetUid == 5 && r.targetName == "bob" && r.adminName == "mod" && r.postId == 100 && r.floor == 23)
        #expect(Ruling.actions(r.request, categoryName: { $0 }) == ["因「灌水」被 -5 鸡腿"])
        #expect(page.records[1].targetName == "UID 0")
        #expect(Ruling.actions(page.records[1].request, categoryName: { $0 }) == ["置顶评论"])

        #expect(SiteClient.parseRulings(["total": 100_000, "data": []]).totalPages == 100)
        #expect(SiteClient.parseRulings(["total": "9223372036854775807", "data": []]).totalPages == 100)   // 不溢出
        #expect(SiteClient.parseRulings(["total": -5, "data": []]).totalPages == 1)
        #expect(SiteClient.parseRulings(["total": 40, "data": []]).totalPages == 2)
        #expect(SiteClient.parseRulings(["total": 41, "data": []]).totalPages == 3)
        #expect(SiteClient.parseRulings(["data": []]).totalPages == 1)
        #expect(throws: SiteError.network("请先登录")) { try SiteClient.decodeLenient(#"{"success":false,"message":"请先登录"}"#) }
    }

    @Test func rulingActionsTranslation() {
        let request = """
        {"coin":{"coin_diff":0},"stardust":{"stardust_diff":3},
         "postSummary":{"title":"新标题","category":"tech","rank":2,"locked":true,"award":false},
         "hideComment":{"status":true},"target":{"uid":8},"suspend":{"status":1,"value":7}}
        """
        let actions = Ruling.actions(request, categoryName: { $0 == "tech" ? "技术" : $0 })
        #expect(actions == ["因「违规」", "+3 星辰", "标题改为「新标题」", "移动至「技术」版块", "阅读权限改为 Lv2",
                            "锁定帖子", "取消推荐阅读", "隐藏全部内容", "禁言 7 天"])
        #expect(Ruling.actions(#"{"suspend":{"status":false},"hideComment":{"status":0}}"#, categoryName: { $0 }) == ["取消隐藏内容", "取消禁言"])
        #expect(Ruling.actions("not json", categoryName: { $0 }) == ["not json"])
        #expect(Ruling.actions(#"{"unknown":1}"#, categoryName: { $0 }) == [#"{"unknown":1}"#])
        #expect(Ruling.actions("", categoryName: { $0 }).isEmpty)

        #expect(Ruling.isWarning("禁言 7 天") && Ruling.isWarning("因「x」被 -5 鸡腿") && Ruling.isWarning("锁定帖子"))
        #expect(!Ruling.isWarning("+3 星辰") && !Ruling.isWarning("设为推荐阅读"))
    }

    // MARK: 找人

    @Test func findPathEncoding() {
        #expect(SiteClient.findPath("  bob  ") == "/api/account/find/bob")
        #expect(SiteClient.findPath("a/b?c#d") == "/api/account/find/a%2Fb%3Fc%23d")
        #expect(SiteClient.findPath("张三") == "/api/account/find/%E5%BC%A0%E4%B8%89")
        #expect(SiteClient.findPath("   ") == nil)
        #expect(SiteClient.findPath("..") == nil && SiteClient.findPath(" . ") == nil)
        #expect(SiteClient.findPath("a.b") == "/api/account/find/a.b")
        #expect(SiteClient.findPath(String(repeating: "x", count: 40)) == "/api/account/find/" + String(repeating: "x", count: 32))
    }

    @Test func findUsersParsesMemberList() async throws {
        let t = FakeTransport()
        t.responses["/api/account/find/bob"] = #"{"success":true,"memberList":[{"member_id":3,"member_name":"bob","rank":4,"coin":"12"}]}"#
        let users = try await SiteClient(transport: t).findUsers(name: "bob")
        #expect(users.map(\.uid) == [3] && users[0].rank == 4 && users[0].coin == 12)
        #expect(try await SiteClient(transport: t).findUsers(name: " ").isEmpty)
        #expect(t.calls.count == 1)
    }

    // MARK: 商家 / 友站解析

    @Test func parseLinksInWebView() async throws {
        let r = JSRunner()
        try await r.start()
        let providers = """
        <div class="nsk-providers"><div class="provider-grid-container">
          <div class="provider"><a href="/space/637" title="RackNerd"><img src="https://edge.nodeseek.com/i/a.png" alt="logo"></a></div>
          <div class="provider"><a href="/space/x" title="NoUid"></a></div>
          <div class="provider"><a href="/space/9"></a></div>
        </div></div>
        """
        let p: [SiteLink] = try await r.call(BridgeScripts.parseLinks, args: ["html": providers, "kind": "providers"])
        #expect(p == [SiteLink(name: "RackNerd", href: "/space/637", uid: 637), SiteLink(name: "NoUid", href: "/space/x", uid: nil)])

        let friends = """
        <div class="nsk-friends"><div class="friends-container">
          <div><a href="https://example.com/" title="T"><img src="https://cdn.example.com/i.png"> <p>示例站</p></a></div>
        </div></div>
        """
        let f: [SiteLink] = try await r.call(BridgeScripts.parseLinks, args: ["html": friends, "kind": "friends"])
        #expect(f == [SiteLink(name: "示例站", href: "https://example.com/", uid: nil)])

        #expect(await r.error(BridgeScripts.parseLinks, args: ["html": "<p>nothing</p>", "kind": "friends"]) != nil)
        #expect(await r.error(BridgeScripts.parseLinks, args: ["html": providers, "kind": "evil"]) != nil)
    }

    // MARK: CommunityModel

    @Test func modelLoadsPagesAndDropsStaleResults() async {
        let src = FakeCommunitySource()
        src.rulingResult = .success(RulingPage(records: [record(1)], totalPages: 3))
        let model = CommunityModel(source: src)
        model.load()
        await yieldUntil { !model.isLoading }
        #expect(model.rulings.map(\.id) == [1] && model.rulingPages == 3)

        model.setRulingPage(9)                                // 夹到最后一页
        await yieldUntil { !model.isLoading }
        #expect(src.rulingCalls == [1, 3] && model.rulingPage == 3)

        // 换账号时在途的旧结果丢弃
        src.suspendRulings = true
        model.load()
        await yieldUntil { src.waiting == 1 }
        model.reset()
        src.resumeRuling(RulingPage(records: [record(99)], totalPages: 1))
        await yieldUntil { false }
        #expect(model.rulings.isEmpty && model.rulingPage == 1 && !model.isLoading)
    }

    @Test func modelClampsWhenTotalShrinks() async {
        let src = FakeCommunitySource()
        src.rulingResult = .success(RulingPage(records: [record(1)], totalPages: 5))
        let model = CommunityModel(source: src)
        model.load()
        await yieldUntil { !model.isLoading }
        model.setRulingPage(5)
        await yieldUntil { !model.isLoading }
        // 刷新时总页数缩到 2：回到第 2 页重新取
        src.rulingResult = .success(RulingPage(records: [record(2)], totalPages: 2))
        model.load(force: true)
        await yieldUntil { src.rulingCalls.count == 4 && !model.isLoading }
        #expect(src.rulingCalls == [1, 5, 5, 2] && model.rulingPage == 2 && model.rulings.map(\.id) == [2])
    }

    @Test func modelErrorAndFind() async {
        let src = FakeCommunitySource()
        src.rulingResult = .failure(SiteError.network("获取失败"))
        let model = CommunityModel(source: src)
        model.load()
        await yieldUntil { !model.isLoading }
        #expect(model.error == "获取失败")

        model.findName = "   "
        model.search()                                        // 切到找人 tab
        await yieldUntil { !model.isLoading }
        #expect(model.tab == .find && src.findCalls.isEmpty && model.found == nil)
        model.findName = "bob"
        model.search()
        await yieldUntil { model.found != nil }
        #expect(src.findCalls == ["bob"] && model.found?.first?.uid == 7)
    }
}
