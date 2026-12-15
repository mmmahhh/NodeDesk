import Testing
import Foundation
@testable import NodeDesk

@MainActor
@Suite struct ParserTests {
    private func runner() async throws -> JSRunner {
        let r = JSRunner()
        try await r.start()
        return r
    }

    private func feed(_ r: JSRunner, _ fixture: String) async throws -> FeedPage {
        try await r.call("return JSON.stringify(NodeDesk.parseFeed(html));", args: ["html": try Fixture.text(fixture)])
    }

    @Test func homeFeedParsesRealPage() async throws {
        let r = try await runner()
        let page = try await feed(r, "home.html")
        #expect(page.items.count == 3)
        #expect(page.currentPage == 1)
        #expect(page.maxPage == 100)

        let first = page.items[0]
        #expect(first.isPinned)
        #expect(first.postId == 832584)
        #expect(first.title == "iLatency公测，一个新的社区内Ping站，邀你共建")
        #expect(first.authorUid == 9)
        #expect(first.authorName == "酒神")
        #expect(first.views == 528893)
        #expect(first.comments == 837)
        #expect(first.lastCommenter == "cainiaome1")
        #expect(first.lastActiveISO == "2026-12-14T10:48:19.000Z")
        #expect(first.categoryName == "Dev")

        #expect(page.items.map(\.categoryKey) == ["dev", "daily", "trade"])
        #expect(page.items.dropFirst().allSatisfy { !$0.isPinned })

        let config = try #require(page.config)
        #expect(config.pageType == "list")
        #expect(config.user == nil)
        #expect(config.commmentPerPage == 10)
        #expect(config.allCategory?.first?.key == "daily")
        #expect(config.allCategory?.contains { $0.adminOnly == true } == true)
    }

    @Test func emptyFeedIsNotAnError() async throws {
        let r = try await runner()
        let page = try await feed(r, "feed-empty.html")
        #expect(page.items.isEmpty)
        #expect(page.maxPage == 1)
    }

    @Test func changedStructureThrows() async throws {
        let r = try await runner()
        for name in ["structure-changed.html", "item-changed.html"] {
            let msg = await r.error("return NodeDesk.parseFeed(html);", args: ["html": try Fixture.text(name)])
            #expect(msg?.contains("STRUCTURE") == true, "\(name): \(msg ?? "nil")")
        }
        let postMsg = await r.error("return NodeDesk.parsePost(html, 0);", args: ["html": try Fixture.text("structure-changed.html")])
        #expect(postMsg?.contains("STRUCTURE") == true)
    }

    @Test func postParsesRealPage() async throws {
        let r = try await runner()
        let html = try Fixture.text("post-multipage.html")
        let post: PostPage = try await r.call("return JSON.stringify(NodeDesk.parsePost(html, postId));",
                                              args: ["html": html, "postId": 1130443])
        #expect(post.postId == 1130443)
        #expect(post.page == 2)
        #expect(post.pageCount == 3)
        #expect(post.perPage == 10)
        #expect(post.op == .init(uid: 79156, name: "aweigh"))
        #expect(post.locked == false)
        #expect(post.comments.map(\.floor) == [11, 12, 13, 14])

        let c = post.comments[2]
        #expect(c.commentId == 15019367)
        #expect(c.poster.name == "hwvps")
        #expect(c.poster.uid == 37655)
        #expect(c.createdISO == "2026-12-15T03:27:35.000Z")
        #expect(c.html.contains("<blockquote>"))
        #expect(c.html.contains("18cm忍不住了是吧"))
        #expect(post.comments.allSatisfy { !$0.html.isEmpty })
    }

    @Test func postIdMismatchThrows() async throws {
        let r = try await runner()
        let msg = await r.error("return NodeDesk.parsePost(html, 1);", args: ["html": try Fixture.text("post-multipage.html")])
        #expect(msg?.contains("STRUCTURE") == true)
    }

    @Test func missingBodyForUnblockedCommentThrows() async throws {
        let r = try await runner()
        let html = try Fixture.text("post-multipage.html")
            .replacingOccurrences(of: "data-comment-id=\"15019379\"", with: "data-comment-id=\"1\"")
        let msg = await r.error("return NodeDesk.parsePost(html, 1130443);", args: ["html": html])
        #expect(msg?.contains("STRUCTURE") == true)
    }
}
