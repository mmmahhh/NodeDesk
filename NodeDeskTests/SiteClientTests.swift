import Testing
import Foundation
@testable import NodeDesk

@MainActor
final class FakeTransport: SiteTransport {
    struct Call: Equatable {
        let path: String
        let method: String
        let body: String?
        let csrf: String?
    }

    var calls: [Call] = []
    /// 带了签名标记（x-dynamic-sign）的请求路径
    var signedPaths: [String] = []
    var responses: [String: String] = [:]   // path -> response text
    var errors: [String: Error] = [:]       // path -> 抛出的错误
    var postPage: PostPage?
    var feedItems: [String: [FeedItem]] = [:]   // 响应文本 -> parseFeed 返回的帖子
    var feedMaxPage = 1

    func http(_ path: String, method: String, body: Data?, headers: [String: String]) async throws -> HTTPRaw {
        calls.append(Call(path: path, method: method, body: body.map { String(decoding: $0, as: UTF8.self) }, csrf: headers["csrf-token"]))
        if headers["x-dynamic-sign"] != nil { signedPaths.append(path) }
        if let error = errors[path] { throw error }
        return HTTPRaw(status: 200, retryAfter: nil, challenge: false, loginRequired: false,
                       text: responses[path] ?? "{\"success\":true}")
    }

    func parseFeed(_ html: String) async throws -> FeedPage {
        FeedPage(items: feedItems[html] ?? [], currentPage: 1, maxPage: feedMaxPage,
                 config: SiteConfig(pageType: "list", user: nil, allCategory: nil, commmentPerPage: 10))
    }

    func parsePost(_ html: String, postId: Int) async throws -> PostPage {
        guard let postPage else { throw SiteError.structureChanged }
        return postPage
    }

    var links: [SiteLink] = []
    func parseLinks(_ html: String, kind: LinkPage) async throws -> [SiteLink] { links }
}

@MainActor
@Suite struct SiteClientTests {
    @Test func feedPaths() throws {
        #expect(try SiteClient.feedPath(category: "all", sort: .reply, page: 1) == "/")
        #expect(try SiteClient.feedPath(category: "all", sort: .reply, page: 3) == "/page-3")
        #expect(try SiteClient.feedPath(category: "award", sort: .reply, page: 1) == "/award")
        #expect(try SiteClient.feedPath(category: "award", sort: .postTime, page: 2) == "/award/page-2?sortBy=postTime")
        #expect(try SiteClient.feedPath(category: "tech", sort: .reply, page: 1) == "/categories/tech")
        #expect(try SiteClient.feedPath(category: "photo-share", sort: .postTime, page: 4) == "/categories/photo-share/page-4?sortBy=postTime")
        for bad in ["../x", "Tech", "a/b", "", String(repeating: "a", count: 33), "tech?x=1"] {
            #expect(throws: SiteError.badPath) { try SiteClient.feedPath(category: bad, sort: .reply, page: 1) }
        }
        #expect(throws: SiteError.badPath) { try SiteClient.feedPath(category: "all", sort: .reply, page: 0) }
    }

    @Test func invalidationTable() {
        let reply = SiteClient.invalidation(for: .reply(postId: 5))
        #expect(reply("post:5:1") && reply("post:5:9") && reply("feed:all:reply:1") && reply("notif:reply") && reply("unread"))
        #expect(!reply("post:50:1") && !reply("dm:list"))

        let mark = SiteClient.invalidation(for: .markViewed(.atMe))
        #expect(mark("notif:atMe") && mark("unread") && !mark("notif:reply"))

        let send = SiteClient.invalidation(for: .sendMessage(to: 7))
        #expect(send("dm:with:7") && send("dm:list") && !send("dm:with:70") && !send("unread"))

        let seen = SiteClient.invalidation(for: .messagesViewed(peer: 7))
        #expect(seen("dm:with:7") && seen("dm:list") && seen("unread"))
    }

    @Test func replyInvalidatesPostCache() async throws {
        let t = FakeTransport()
        t.postPage = PostPage(postId: 5, title: "t", category: nil, categoryWord: nil, page: 1, pageCount: 1, perPage: 10,
                              views: 0, locked: false, op: .init(uid: 1, name: "a"), comments: [], user: nil)
        let client = SiteClient(transport: t)
        _ = try await client.post(id: 5, page: 1)
        _ = try await client.post(id: 5, page: 1)
        #expect(t.calls.filter { $0.path == "/post-5-1" }.count == 1)

        try await client.reply(postId: 5, content: "hi")
        let write = try #require(t.calls.last)
        #expect(write.method == "POST")
        #expect(write.path == "/api/content/new-comment")
        #expect(write.csrf?.count == 16)
        let body = try JSONSerialization.jsonObject(with: Data(write.body!.utf8)) as! [String: Any]
        #expect(body["postId"] as? Int == 5)
        #expect(body["mode"] as? String == "new-comment")

        _ = try await client.post(id: 5, page: 1)
        #expect(t.calls.filter { $0.path == "/post-5-1" }.count == 2)
    }

    @Test func readFailureEnvelopeThrows() async throws {
        let t = FakeTransport()
        t.responses["/api/notification/reply-to-me/list"] = try Fixture.text("api/list-fail.json")
        let client = SiteClient(transport: t)
        await #expect(throws: SiteError.network("请先登录")) { _ = try await client.notifications(.reply) }
    }

    @Test func writeFailureEnvelopeThrowsAndKeepsCache() async throws {
        let t = FakeTransport()
        t.responses["/api/notification/unread-count"] = try Fixture.text("api/unread-count.json")
        t.responses["/api/notification/message/send"] = try Fixture.text("api/action-fail.json")
        let client = SiteClient(transport: t)
        _ = try await client.unreadCount()
        await #expect(throws: SiteError.network("内容过短")) { try await client.sendMessage(to: 3, content: "x") }
        _ = try await client.unreadCount()
        #expect(t.calls.filter { $0.path == "/api/notification/unread-count" }.count == 1)
    }

    @Test func markViewedBodies() async throws {
        let t = FakeTransport()
        let client = SiteClient(transport: t)
        try await client.markViewed(.reply, ids: [1, 2])
        try await client.markViewed(.atMe, ids: [3])
        try await client.markAllViewed(.reply)
        try await client.markMessagesViewed(peer: 9, ids: [4])
        try await client.markViewed(.reply, ids: [])   // 空列表不发请求
        #expect(t.calls.map(\.path) == [
            "/api/notification/reply-to-me/markViewed",
            "/api/notification/at-me/markViewed",
            "/api/notification/reply-to-me/markViewed?all=true",
            "/api/notification/message/markViewed",
        ])
        #expect(t.calls.map(\.body) == ["{\"replys\":[1,2]}", "{\"atMe\":[3]}", nil, "{\"messages\":[4]}"])
    }

    @Test func inboxReadsDecode() async throws {
        let t = FakeTransport()
        t.responses["/api/notification/message/list"] = try Fixture.text("api/message-list.json")
        t.responses["/api/notification/message/with/100"] = try Fixture.text("api/message-with.json")
        let client = SiteClient(transport: t)
        #expect(try await client.conversations().count == 1)
        #expect(try await client.conversation(with: 100).msgArray.count == 2)
        await #expect(throws: SiteError.badPath) { _ = try await client.conversation(with: 0) }
    }

    @Test func csrfTokenShape() {
        let token = SiteClient.csrfToken()
        #expect(token.count == 16)
        #expect(token.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber) })
        #expect(SiteClient.csrfToken() != token)
    }

    @Test func searchPathsEncodeQuery() throws {
        #expect(try SiteClient.searchPath(query: "vps", sort: .reply, page: 1) == "/search?q=vps&page=1")
        #expect(try SiteClient.searchPath(query: "a&b=c+d", sort: .postTime, page: 2)
                == "/search?q=a%26b%3Dc%2Bd&page=2&sortBy=postTime")
        let zh = try SiteClient.searchPath(query: " 甲骨文  优惠 ", sort: .reply, page: 1)
        #expect(zh == "/search?q=%E7%94%B2%E9%AA%A8%E6%96%87%20%E4%BC%98%E6%83%A0&page=1")
        for bad in ["", "   ", String(repeating: "x", count: 101)] {
            #expect(throws: SiteError.badPath) { try SiteClient.searchPath(query: bad, sort: .reply, page: 1) }
        }
        #expect(throws: SiteError.badPath) { try SiteClient.searchPath(query: "x", sort: .reply, page: 0) }
    }

    @Test func searchAndFeedCachesAreIsolated() async throws {
        let t = FakeTransport()
        let client = SiteClient(transport: t)
        _ = try await client.feed(category: "all", sort: .reply, page: 1)
        _ = try await client.feed(category: "all", sort: .reply, page: 1, query: "a")
        _ = try await client.feed(category: "all", sort: .reply, page: 1, query: "b")
        _ = try await client.feed(category: "all", sort: .reply, page: 1, query: " a ")   // 规范化后命中 a 的缓存
        _ = try await client.feed(category: "all", sort: .reply, page: 1)
        #expect(t.calls.map(\.path) == ["/", "/search?q=a&page=1", "/search?q=b&page=1"])
        async let x = client.feed(category: "all", sort: .reply, page: 2, query: "a")
        async let y = client.feed(category: "all", sort: .reply, page: 2, query: "b")
        _ = try await (x, y)
        #expect(t.calls.count == 5)
    }

    @Test func newWriteInvalidations() {
        let reply = SiteClient.invalidation(for: .reply(postId: 5))
        #expect(reply("search:vps:reply:1") && reply("user:9:comments:1"))
        let vote = SiteClient.invalidation(for: .vote(postId: 5))
        #expect(vote("post:5:2") && !vote("post:50:1") && !vote("feed:all:reply:1"))
        let post = SiteClient.invalidation(for: .newDiscussion)
        #expect(post("feed:tech:reply:2") && post("search:a:reply:1") && post("user:3:posts:1") && !post("post:1:1"))
        let follow = SiteClient.invalidation(for: .follow(uid: 7))
        #expect(follow("user:7:info") && !follow("user:70:info") && !follow("user:7:posts:1"))
    }

    @Test func writeBodies() async throws {
        let t = FakeTransport()
        let client = SiteClient(transport: t)
        t.responses["/api/statistics/upvote"] = #"{"success":true,"current":4}"#
        t.responses["/api/statistics/collection"] = #"{"success":true,"message":"removed"}"#
        t.responses["/api/content/new-discussion"] = #"{"success":true,"postId":123}"#
        #expect(try await client.vote(.upvote, commentId: 11, postId: 5) == 4)
        #expect(try await client.vote(.like, commentId: 11, postId: 5) == nil)
        #expect(try await client.setCollected(false, postId: 5) == false)
        #expect(try await client.newDiscussion(title: "t", category: "tech", content: "c", rank: 0) == 123)
        try await client.setFollowing(true, uid: 7)
        try await client.setFollowing(false, uid: 7)
        #expect(t.calls.map(\.path) == ["/api/statistics/upvote", "/api/statistics/like", "/api/statistics/collection",
                                         "/api/content/new-discussion", "/api/fans/add", "/api/fans/del"])
        #expect(t.calls.allSatisfy { $0.method == "POST" && $0.csrf?.count == 16 })
        func body(_ i: Int) -> [String: AnyHashable] {
            try! JSONSerialization.jsonObject(with: Data(t.calls[i].body!.utf8)) as! [String: AnyHashable]
        }
        #expect(body(0) == ["commentId": 11, "action": "add"])
        #expect(body(2) == ["postId": 5, "action": "remove"])
        #expect(body(3) == ["title": "t", "category": "tech", "content": "c", "mode": "new-discussion", "rank": 0])
        #expect(body(4) == ["followed_member_id": 7])
        await #expect(throws: SiteError.badPath) { _ = try await client.newDiscussion(title: "t", category: "../x", content: "c", rank: 0) }
        // 阅读限制：0、1、20、255 放行，其余不发请求
        let before = t.calls.count
        for bad in [-1, 21, 256] {
            await #expect(throws: SiteError.badPath) { _ = try await client.newDiscussion(title: "t", category: "tech", content: "c", rank: bad) }
        }
        #expect(t.calls.count == before)
        for ok in [1, 20, 255] { _ = try await client.newDiscussion(title: "t", category: "tech", content: "c", rank: ok) }
        #expect(t.calls.count == before + 3)
        #expect(try JSONSerialization.jsonObject(with: Data(t.calls.last!.body!.utf8)) as? [String: AnyHashable] == ["title": "t", "category": "tech", "content": "c", "mode": "new-discussion", "rank": 255])
    }

    @Test func userAndQuotaReadsDecode() async throws {
        let t = FakeTransport()
        let client = SiteClient(transport: t)
        t.responses["/api/account/getInfo/1"] = #"{"success":true,"detail":{"member_id":1,"member_name":"Lloyd","rank":6,"coin":8512,"stardust":21,"bio":"b","created_at":"2022-11-23T17:11:12.000Z","nPost":26,"nComment":90,"follows":0,"fans":85,"roles":[{"id":1,"name":"creater","display_text":"服主"}]}}"#
        t.responses["/api/content/list-discussions?uid=1&page=2"] = #"{"success":true,"discussions":[{"rank":0,"title":"t","post_id":619803}]}"#
        t.responses["/api/content/list-comments?uid=1&page=1"] = #"{"success":true,"comments":[{"floor_id":3,"post_id":9,"rank":0,"text":"x","title":"t"}]}"#
        t.responses["/api/progress/today?scope=freelike"] = #"{"maxFreeLike":3,"freeLikeUsed":1}"#
        let info = try await client.userInfo(uid: 1)
        #expect(info.member_name == "Lloyd" && info.fans == 85 && info.roles?.first?.display_text == "服主")
        #expect(try await client.userDiscussions(uid: 1, page: 2).map(\.post_id) == [619803])
        #expect(try await client.userComments(uid: 1, page: 1).first?.floor_id == 3)
        #expect(try await client.freeLikeQuota().remaining == 2)
        _ = try await client.freeLikeQuota()
        #expect(t.calls.filter { $0.path.hasPrefix("/api/progress") }.count == 2)   // 额度不缓存
    }
}

@MainActor
@Suite struct CreatePollTests {
    @Test func createPollSignedAndValidated() async throws {
        let t = FakeTransport()
        let client = SiteClient(transport: t)
        t.responses["/api/vote/info"] = #"{"success":true,"vote":{"id":321}}"#
        let poll = PollDraft(title: "  用哪家？ ", items: [" A ", "B"], single: false, isPublic: false)
        #expect(try await client.createPoll(poll) == 321)
        #expect(t.calls.last?.path == "/api/vote/info" && t.calls.last?.method == "POST" && t.signedPaths == ["/api/vote/info"])
        #expect(try JSONSerialization.jsonObject(with: Data(t.calls.last!.body!.utf8)) as? [String: AnyHashable]
                == ["title": "用哪家？", "items": ["A", "B"], "multiple": true, "isPublic": false])
        #expect(PollDraft.embed(id: 321) == " nsapp://vote?id=321 ")
        let before = t.calls.count
        for bad in [PollDraft(title: " ", items: ["A"]), PollDraft(title: "t", items: ["A", "  "]), PollDraft(title: "t", items: [])] {
            await #expect(throws: SiteError.badPath) { _ = try await client.createPoll(bad) }
        }
        #expect(t.calls.count == before)
        t.responses["/api/vote/info"] = #"{"success":false,"message":"太频繁"}"#
        await #expect(throws: PollRejected(message: "太频繁")) { _ = try await client.createPoll(PollDraft(title: "t", items: ["A"])) }
        t.responses["/api/vote/info"] = #"{"success":true}"#
        await #expect(throws: SiteError.structureChanged) { _ = try await client.createPoll(PollDraft(title: "t", items: ["A"])) }
        #expect(PollDraft().validationMessage == "标题不可以为空白")
        #expect(PollDraft(title: "t").validationMessage == "不可以有空白选项")
    }
}
