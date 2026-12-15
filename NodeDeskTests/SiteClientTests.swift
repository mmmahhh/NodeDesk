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
    var responses: [String: String] = [:]   // path -> response text
    var postPage: PostPage?

    func http(_ path: String, method: String, body: Data?, headers: [String: String]) async throws -> HTTPRaw {
        calls.append(Call(path: path, method: method, body: body.map { String(decoding: $0, as: UTF8.self) }, csrf: headers["csrf-token"]))
        return HTTPRaw(status: 200, retryAfter: nil, challenge: false, loginRequired: false,
                       text: responses[path] ?? "{\"success\":true}")
    }

    func parseFeed(_ html: String) async throws -> FeedPage {
        FeedPage(items: [], currentPage: 1, maxPage: 1, config: SiteConfig(pageType: "list", user: nil, allCategory: nil, commmentPerPage: 10))
    }

    func parsePost(_ html: String, postId: Int) async throws -> PostPage {
        guard let postPage else { throw SiteError.structureChanged }
        return postPage
    }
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
}
