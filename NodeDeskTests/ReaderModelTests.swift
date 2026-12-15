import Testing
import Foundation
@testable import NodeDesk

/// Testing 也有 Comment 类型
typealias Comment = NodeDesk.Comment

func comment(_ id: Int, floor: Int, uid: Int = 2) -> Comment {
    Comment(commentId: id, floor: floor, pinned: false, hot: false,
            poster: Poster(uid: uid, name: "u\(uid)", avatar: "/avatar/\(uid).png", isOp: uid == 1, isMe: false),
            createdISO: nil, createdText: "", markdown: "", html: "<p>\(floor)</p>", upvotes: 0, likes: 0, blocked: false)
}

func postPage(_ id: Int, page: Int, pageCount: Int, perPage: Int = 10, comments: [Comment]) -> PostPage {
    PostPage(postId: id, title: "p\(id)", category: "daily", categoryWord: "日常", page: page, pageCount: pageCount,
             perPage: perPage, views: 0, locked: false, op: .init(uid: 1, name: "op"), comments: comments, user: nil)
}

@MainActor
final class FakePostSource: PostSource {
    struct Request: Equatable { let id: Int; let page: Int; let force: Bool }
    var requests: [Request] = []
    var replies: [String] = []
    var replyError: SiteError?
    private var pending: [CheckedContinuation<PostPage, Error>] = []

    var waiting: Int { pending.count }

    func post(id: Int, page: Int, force: Bool) async throws -> PostPage {
        requests.append(.init(id: id, page: page, force: force))
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { pending.append($0) }
        } onCancel: {
            Task { @MainActor in self.cancelledReads += 1 }
        }
    }

    var replyGate: Gate?
    /// 被取消的读取次数（切换帖子应取消旧请求）
    var cancelledReads = 0

    func reply(postId: Int, content: String) async throws {
        if let replyGate { try await replyGate.wait() }
        if let replyError { throw replyError }
        replies.append(content)
    }

    func complete(_ page: PostPage, at index: Int = 0) {
        pending.remove(at: index).resume(returning: page)
    }

    func fail(_ index: Int = 0) {
        pending.remove(at: index).resume(throwing: SiteError.http(502))
    }
}

/// 第 page 页的楼层：每页 perPage 条，第 1 页从 0 楼（主帖）开始
func floors(page: Int, perPage: Int = 10, upTo last: Int = .max) -> [Comment] {
    let start = page == 1 ? 0 : (page - 1) * perPage + 1
    let end = min(page * perPage, last)
    guard start <= end else { return [] }
    return (start...end).map { comment(1000 + $0, floor: $0, uid: $0 == 0 ? 1 : 2) }
}

@MainActor
@Suite struct ReaderModelTests {
    @Test func pageOfFloor() {
        #expect(ReaderModel.page(ofFloor: 0, perPage: 10) == 1)
        #expect(ReaderModel.page(ofFloor: 1, perPage: 10) == 1)
        #expect(ReaderModel.page(ofFloor: 10, perPage: 10) == 1)
        #expect(ReaderModel.page(ofFloor: 11, perPage: 10) == 2)
        #expect(ReaderModel.page(ofFloor: 31, perPage: 15) == 3)
        #expect(ReaderModel.page(ofFloor: 30, perPage: 15) == 2)
    }

    @Test func stalePostResultIsDropped() async {
        let src = FakePostSource()
        let model = ReaderModel(source: src)
        model.open(postId: 1)
        await yieldUntil { src.waiting == 1 }
        model.open(postId: 2)
        await yieldUntil { src.waiting == 2 }
        src.complete(postPage(2, page: 1, pageCount: 1, comments: floors(page: 1)), at: 1)
        await yieldUntil { model.phase == .ready }
        src.complete(postPage(1, page: 1, pageCount: 1, comments: [comment(1, floor: 0)]), at: 0)
        for _ in 0..<20 { await Task.yield() }
        #expect(model.postId == 2)
        #expect(model.info?.postId == 2)
        #expect(model.comments.count == 11)
    }

    @Test func openAtFloorReadsFirstPageThenRealPage() async {
        let src = FakePostSource()
        let model = ReaderModel(source: src)
        // 每页条数不能靠猜：先读第 1 页拿到 perPage=15，35 楼在第 3 页
        model.open(postId: 5, floor: 35)
        await yieldUntil { src.waiting == 1 }
        #expect(src.requests.last?.page == 1)
        src.complete(postPage(5, page: 1, pageCount: 4, perPage: 15, comments: floors(page: 1, perPage: 15)))
        await yieldUntil { src.waiting == 1 }
        #expect(src.requests.last?.page == 3)
        src.complete(postPage(5, page: 3, pageCount: 4, perPage: 15, comments: floors(page: 3, perPage: 15)))
        await yieldUntil { model.scrollTarget != nil }
        #expect(model.scrollTarget?.floor == 35)
        #expect(model.loadedPages.keys.sorted() == [1, 3])
        #expect(model.gaps == [2...2])
    }

    @Test func pageIsStoredUnderReturnedPageNumber() async {
        let src = FakePostSource()
        let model = ReaderModel(source: src)
        model.open(postId: 5, page: 9)
        await yieldUntil { src.waiting == 1 }
        // 请求超出范围，站点返回了第 2 页
        src.complete(postPage(5, page: 2, pageCount: 2, comments: floors(page: 2, upTo: 12)))
        await yieldUntil { model.phase == .ready }
        #expect(model.loadedPages.keys.sorted() == [2])
    }

    @Test func refreshDiscardsStaleRequestOfOtherPage() async {
        let src = FakePostSource()
        let model = ReaderModel(source: src)
        model.open(postId: 5)
        await yieldUntil { src.waiting == 1 }
        src.complete(postPage(5, page: 1, pageCount: 2, comments: floors(page: 1, upTo: 3)))
        await yieldUntil { model.phase == .ready }
        model.loadNextPage()                                  // 第 2 页在途
        await yieldUntil { src.waiting == 1 }
        model.refresh()                                       // 换代次，第 1、2 页都强制重拉
        await yieldUntil { src.waiting == 2 }
        src.complete(postPage(5, page: 1, pageCount: 3, comments: floors(page: 1, upTo: 4)), at: 1)
        await yieldUntil { src.waiting == 2 }
        src.complete(postPage(5, page: 2, pageCount: 2, comments: [comment(1, floor: 99)]), at: 0)   // 旧的第 2 页晚到
        for _ in 0..<20 { await Task.yield() }
        #expect(model.loadedPages[2] == nil)
        #expect(model.pageCount == 3)
        #expect(src.requests.filter(\.force).map(\.page) == [1, 2])
    }

    @Test func replyFinishingAfterSwitchingPostLeavesNewPostAlone() async throws {
        let src = FakePostSource()
        src.replyGate = Gate()
        let model = ReaderModel(source: src)
        model.open(postId: 5)
        await yieldUntil { src.waiting == 1 }
        src.complete(postPage(5, page: 1, pageCount: 1, comments: floors(page: 1, upTo: 2)))
        await yieldUntil { model.phase == .ready }
        model.drafts[5] = "hi"
        let replying = Task { try await model.reply("hi") }
        await yieldUntil { src.replyGate!.waiting == 1 }
        model.open(postId: 6)
        await yieldUntil { src.waiting == 1 }
        src.replyGate!.openNext()
        try await replying.value
        #expect(src.replies == ["hi"])
        #expect(model.drafts[5] == nil)
        #expect(src.requests.map(\.id) == [5, 6])            // 没有替帖子 6 强制刷新
        #expect(model.scrollTarget == nil)
    }

    @Test func draftEditedDuringReplyIsKept() async throws {
        let src = FakePostSource()
        src.replyGate = Gate()
        let model = ReaderModel(source: src)
        model.open(postId: 5)
        await yieldUntil { src.waiting == 1 }
        src.complete(postPage(5, page: 1, pageCount: 1, comments: floors(page: 1, upTo: 2)))
        await yieldUntil { model.phase == .ready }
        let replying = Task { try await model.reply("first") }
        await yieldUntil { src.replyGate!.waiting == 1 }
        model.drafts[5] = "second"
        src.replyGate!.openNext()
        await yieldUntil { src.waiting == 1 }
        src.complete(postPage(5, page: 1, pageCount: 1, comments: floors(page: 1, upTo: 3)))
        try await replying.value
        #expect(model.drafts[5] == "second")
    }

    @Test func lateTargetPageOfOldPostDoesNotScrollNewPost() async {
        let src = FakePostSource()
        let model = ReaderModel(source: src)
        model.open(postId: 5, floor: 35)
        await yieldUntil { src.waiting == 1 }
        src.complete(postPage(5, page: 1, pageCount: 4, perPage: 15, comments: floors(page: 1, perPage: 15)))
        await yieldUntil { src.waiting == 1 }                 // 帖子 5 的第 3 页在途
        model.open(postId: 6)
        await yieldUntil { src.waiting == 2 }
        src.complete(postPage(5, page: 3, pageCount: 4, perPage: 15, comments: floors(page: 3, perPage: 15)), at: 0)
        for _ in 0..<20 { await Task.yield() }
        #expect(model.scrollTarget == nil)
        #expect(model.postId == 6)
    }

    @Test func switchingPostCancelsOldRead() async {
        let src = FakePostSource()
        let model = ReaderModel(source: src)
        model.open(postId: 5)
        await yieldUntil { src.waiting == 1 }
        model.open(postId: 6)
        await yieldUntil { src.cancelledReads == 1 }
        #expect(src.cancelledReads == 1)
    }

    @Test func openingAnotherPostClearsScrollTarget() async {
        let src = FakePostSource()
        let model = ReaderModel(source: src)
        model.open(postId: 5)
        await yieldUntil { src.waiting == 1 }
        src.complete(postPage(5, page: 1, pageCount: 1, comments: floors(page: 1, upTo: 5)))
        await yieldUntil { model.phase == .ready }
        model.scroll(to: 5)
        model.open(postId: 6)
        #expect(model.scrollTarget == nil)
    }

    @Test func jumpToLastPageListsGap() async {
        let src = FakePostSource()
        let model = ReaderModel(source: src)
        model.open(postId: 5)
        await yieldUntil { src.waiting == 1 }
        src.complete(postPage(5, page: 1, pageCount: 6, comments: floors(page: 1)))
        await yieldUntil { model.phase == .ready }
        model.jumpToLastPage()
        await yieldUntil { src.waiting == 1 }
        #expect(src.requests.last?.page == 6)
        src.complete(postPage(5, page: 6, pageCount: 6, comments: floors(page: 6, upTo: 53)))
        await yieldUntil { model.scrollTarget != nil }
        #expect(model.gaps == [2...5])
        #expect(model.nextPage == nil)
        #expect(model.scrollTarget?.floor == 53)   // 最后一层
    }

    @Test func pinnedCommentRepeatedAcrossPagesShowsOnce() async {
        let src = FakePostSource()
        let model = ReaderModel(source: src)
        // 第 1 页的 3 楼（commentId 1003）被置顶，第 2 页开头又出现一次
        let pinned = comment(1003, floor: 3)
        model.open(postId: 5)
        await yieldUntil { src.waiting == 1 }
        src.complete(postPage(5, page: 1, pageCount: 2, comments: floors(page: 1)))
        await yieldUntil { model.phase == .ready }
        model.loadNextPage()
        await yieldUntil { src.waiting == 1 }
        src.complete(postPage(5, page: 2, pageCount: 2, comments: [pinned] + floors(page: 2, upTo: 12)))
        await yieldUntil { model.loadedPages[2] != nil }
        #expect(model.comments.filter { $0.commentId == 1003 }.count == 1)
        #expect(model.comments.map(\.floor) == Array(0...12))
    }

    @Test func switchingPostCancelsReloadAfterReply() async throws {
        let src = FakePostSource()
        let model = ReaderModel(source: src)
        model.open(postId: 5)
        await yieldUntil { src.waiting == 1 }
        src.complete(postPage(5, page: 1, pageCount: 1, comments: floors(page: 1, upTo: 2)))
        await yieldUntil { model.phase == .ready }
        let replying = Task { try await model.reply("hi") }
        await yieldUntil { src.waiting == 1 }                 // 回复后的强制刷新在途
        model.open(postId: 6)
        await yieldUntil { src.cancelledReads == 1 }
        // 假数据源不会自己结束被取消的请求：让帖子 5 的旧请求返回，回复才能结束
        src.complete(postPage(5, page: 1, pageCount: 1, comments: floors(page: 1, upTo: 3)), at: 0)
        try await replying.value
        #expect(src.cancelledReads == 1)
        #expect(model.postId == 6)
        #expect(model.scrollTarget == nil)
    }

    @Test func failedNextPageRetriesSamePage() async {
        let src = FakePostSource()
        let model = ReaderModel(source: src)
        model.open(postId: 5)
        await yieldUntil { src.waiting == 1 }
        src.complete(postPage(5, page: 1, pageCount: 3, comments: floors(page: 1)))
        await yieldUntil { model.phase == .ready }
        model.loadNextPage()
        await yieldUntil { src.waiting == 1 }
        src.fail()
        await yieldUntil { model.pageError != nil }
        #expect(model.loadingPages.isEmpty)
        model.loadNextPage()
        await yieldUntil { src.waiting == 1 }
        #expect(src.requests.map(\.page) == [1, 2, 2])
    }

    @Test func replyOnFullLastPageLoadsNewLastPage() async throws {
        let src = FakePostSource()
        let model = ReaderModel(source: src)
        model.open(postId: 5)
        await yieldUntil { src.waiting == 1 }
        src.complete(postPage(5, page: 1, pageCount: 2, comments: floors(page: 1)))
        await yieldUntil { model.phase == .ready }
        model.loadNextPage()
        await yieldUntil { src.waiting == 1 }
        src.complete(postPage(5, page: 2, pageCount: 2, comments: floors(page: 2)))   // 11–20 楼，满页
        await yieldUntil { model.loadedPages[2] != nil }

        model.drafts[5] = "hi"
        let replying = Task { try await model.reply("hi") }
        await yieldUntil { src.waiting == 1 }
        #expect(src.requests.last == .init(id: 5, page: 2, force: true))
        src.complete(postPage(5, page: 2, pageCount: 3, comments: floors(page: 2)))
        await yieldUntil { src.waiting == 1 }
        #expect(src.requests.last == .init(id: 5, page: 3, force: true))
        src.complete(postPage(5, page: 3, pageCount: 3, comments: floors(page: 3, upTo: 21)))
        try await replying.value
        #expect(src.replies == ["hi"])
        #expect(model.drafts[5] == nil)
        #expect(model.comments.last?.floor == 21)
        #expect(model.scrollTarget?.floor == 21)
    }

    @Test func oldPageReadLosesToForcedReload() async throws {
        let src = FakePostSource()
        let model = ReaderModel(source: src)
        model.open(postId: 5)
        await yieldUntil { src.waiting == 1 }
        src.complete(postPage(5, page: 1, pageCount: 1, comments: floors(page: 1, upTo: 3)))
        await yieldUntil { model.phase == .ready }
        model.load(page: 1)                    // 一个普通读取还没回来
        await yieldUntil { src.waiting == 1 }
        let replying = Task { try await model.reply("x") }
        await yieldUntil { src.waiting == 2 }
        src.complete(postPage(5, page: 1, pageCount: 1, comments: floors(page: 1, upTo: 4)), at: 1)  // 强制请求先回来
        try await replying.value
        src.complete(postPage(5, page: 1, pageCount: 1, comments: floors(page: 1, upTo: 3)), at: 0)  // 旧读取晚到
        for _ in 0..<20 { await Task.yield() }
        #expect(model.comments.last?.floor == 4)
    }

    @Test func replyFailureKeepsDraft() async {
        let src = FakePostSource()
        src.replyError = .network("内容过短")
        let model = ReaderModel(source: src)
        model.open(postId: 5)
        await yieldUntil { src.waiting == 1 }
        src.complete(postPage(5, page: 1, pageCount: 1, comments: floors(page: 1, upTo: 1)))
        await yieldUntil { model.phase == .ready }
        model.drafts[5] = "x"
        await #expect(throws: SiteError.network("内容过短")) { try await model.reply("x") }
        #expect(model.drafts[5] == "x")
    }

    @Test func documentMapping() async {
        let src = FakePostSource()
        let model = ReaderModel(source: src)
        model.open(postId: 5)
        await yieldUntil { src.waiting == 1 }
        var list = floors(page: 1, upTo: 2)
        list[2] = Comment(commentId: 9, floor: 2, pinned: false, hot: false, poster: list[2].poster, createdISO: nil,
                          createdText: "", markdown: "", html: "<p>secret</p>", upvotes: 0, likes: 0, blocked: true)
        src.complete(postPage(5, page: 1, pageCount: 1, comments: list))
        await yieldUntil { model.phase == .ready }
        let doc = try! #require(model.document())
        #expect(doc.title == "p5")
        #expect(doc.categoryName == "日常")
        #expect(doc.floors.map(\.isOp) == [true, false, false])
        #expect(!doc.floors[2].html.contains("secret"))
    }
}
