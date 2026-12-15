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
    var voteGate: Gate?
    var votes: [(VoteKind, Int)] = []
    var voteResult: Int? = 7
    var voteError: SiteError?
    var quota = FreeLikeQuota(maxFreeLike: 3, freeLikeUsed: 1)
    var quotaCalls = 0
    var collectCalls: [Bool] = []

    func vote(_ kind: VoteKind, commentId: Int, postId: Int) async throws -> Int? {
        if let voteGate { try await voteGate.wait() }
        try Task.checkCancellation()
        if let voteError { throw voteError }
        votes.append((kind, commentId))
        return voteResult
    }

    func freeLikeQuota() async throws -> FreeLikeQuota {
        quotaCalls += 1
        return quota
    }

    func setCollected(_ collected: Bool, postId: Int) async throws -> Bool {
        if let voteGate { try await voteGate.wait() }
        collectCalls.append(collected)
        return collected
    }
    /// 被取消的读取次数（切换帖子应取消旧请求）
    var cancelledReads = 0

    var pollCalls: [Int] = []
    private var pollPending: [CheckedContinuation<PollInfo, Error>] = []
    var pollWaiting: Int { pollPending.count }

    func pollInfo(id: Int) async throws -> PollInfo {
        pollCalls.append(id)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { pollPending.append($0) }
        } onCancel: {
            Task { @MainActor in self.cancelledPollReads += 1 }
        }
    }
    var cancelledPollReads = 0

    /// 楼层徽标：记录请求顺序和同时在途的最大数
    var badgeCalls: [Int] = []
    var badgeGate: Gate?
    var badgeErrors: [Int: Error] = [:]
    var badgeInFlight = 0
    var badgeMaxInFlight = 0
    func userBadge(uid: Int) async throws -> UserBadge {
        badgeCalls.append(uid)
        badgeInFlight += 1
        badgeMaxInFlight = max(badgeMaxInFlight, badgeInFlight)
        defer { badgeInFlight -= 1 }
        if let badgeGate { try await badgeGate.wait() }
        if let e = badgeErrors[uid] { throw e }
        return UserBadge(rank: uid % 7, joinedAt: Date(timeIntervalSince1970: 0))
    }

    var voteCalls: [[Int]] = []
    var pollVoteGate: Gate?
    var pollVoteError: Error?
    func votePoll(itemIds: [Int]) async throws {
        voteCalls.append(itemIds)
        if let pollVoteGate { try? await pollVoteGate.wait() }
        if let pollVoteError { throw pollVoteError }
    }

    func completePoll(_ info: PollInfo, at index: Int = 0) {
        pollPending.remove(at: index).resume(returning: info)
    }

    func failPoll(_ error: Error, at index: Int = 0) {
        pollPending.remove(at: index).resume(throwing: error)
    }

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

    // MARK: - 点赞 / 投喂 / 收藏

    private func ready(_ src: FakePostSource, upTo: Int = 3) async -> ReaderModel {
        let model = ReaderModel(source: src)
        model.open(postId: 5)
        await yieldUntil { src.waiting == 1 }
        src.complete(postPage(5, page: 1, pageCount: 1, comments: floors(page: 1, upTo: upTo)))
        await yieldUntil { model.phase == .ready }
        return model
    }

    @Test func upvoteMarksCommentWithReturnedCount() async {
        let src = FakePostSource()
        let model = await ready(src)
        model.upvote(floor: 2)
        await yieldUntil { !model.voteOverlay.isEmpty }
        let c = model.comments.first { $0.floor == 2 }!
        #expect(c.upvoted && c.upvotes == 7)
        #expect(src.votes.map(\.1) == [1002])
        model.upvote(floor: 2)                                // 已赞，不再发
        for _ in 0..<10 { await Task.yield() }
        #expect(src.votes.count == 1)
    }

    @Test func staleReadStartedBeforeVoteDoesNotOverwrite() async {
        let src = FakePostSource()
        let model = await ready(src)
        model.refresh()                                        // 旧读取在写之前发出
        await yieldUntil { src.waiting == 1 }
        model.upvote(floor: 2)
        await yieldUntil { !model.voteOverlay.isEmpty }
        src.complete(postPage(5, page: 1, pageCount: 1, comments: floors(page: 1, upTo: 3)))   // 不含点赞
        for _ in 0..<20 { await Task.yield() }
        #expect(model.comments.first { $0.floor == 2 }!.upvoted)
        // 写成功之后才发出的读取会把覆盖层撤掉，以站点数据为准
        model.refresh()
        await yieldUntil { src.waiting == 1 }
        var fresh = floors(page: 1, upTo: 3)
        fresh[2].upvoted = true; fresh[2].upvotes = 8
        src.complete(postPage(5, page: 1, pageCount: 1, comments: fresh))
        await yieldUntil { model.voteOverlay.isEmpty }
        #expect(model.comments.first { $0.floor == 2 }!.upvotes == 8)
    }

    @Test func concurrentVotesOnTwoFloorsBothKept() async {
        let src = FakePostSource()
        src.voteGate = Gate()
        let model = await ready(src)
        model.upvote(floor: 1)
        model.upvote(floor: 2)
        await yieldUntil { src.voteGate!.waiting == 2 }
        src.voteGate!.openNext()
        src.voteGate!.openNext()
        await yieldUntil { model.voteOverlay.count == 2 }
        #expect(model.comments.filter(\.upvoted).map(\.floor) == [1, 2])
    }

    @Test func likeAsksWithFreshQuotaAndIsExclusive() async {
        let src = FakePostSource()
        let model = await ready(src)
        model.requestLike(floor: 1)
        model.requestLike(floor: 2)                            // 同一时间只允许一个投喂
        await yieldUntil { model.likeConfirm != nil }
        #expect(model.likeConfirm?.intent.floor == 1)
        #expect(model.likeConfirm?.freeRemaining == 2)
        #expect(src.quotaCalls == 1)
        #expect(src.votes.isEmpty)                             // 确认前不发
        model.confirmLike()
        await yieldUntil { !model.isLiking }
        #expect(src.votes.map(\.0) == [.like])
        model.requestLike(floor: 2)
        await yieldUntil { model.likeConfirm != nil }
        model.cancelLike()
        for _ in 0..<10 { await Task.yield() }
        #expect(src.votes.count == 1)
        #expect(src.quotaCalls == 2)                           // 每次都重新查额度
    }

    @Test func switchingPostDuringConfirmSendsNothing() async {
        let src = FakePostSource()
        let model = await ready(src)
        model.requestLike(floor: 1)
        await yieldUntil { model.likeConfirm != nil }
        let stale = model.likeConfirm!
        model.open(postId: 6)                                  // 确认框还开着就切帖
        #expect(model.likeConfirm == nil)
        model.likeConfirm = stale                              // 模拟旧确认框晚点被点
        model.confirmLike()
        for _ in 0..<10 { await Task.yield() }
        #expect(src.votes.isEmpty)
    }

    @Test func queuedVoteIsCancelledWhenSwitchingAwayAndBack() async {
        let src = FakePostSource()
        src.voteGate = Gate()
        let model = await ready(src)
        model.upvote(floor: 1)
        await yieldUntil { src.voteGate!.waiting == 1 }        // 还在排队等许可
        model.open(postId: 6)
        model.open(postId: 5)                                  // A→B→A
        src.voteGate!.openNext()
        for _ in 0..<20 { await Task.yield() }
        #expect(src.votes.isEmpty)                             // 任务已取消，没发出
        #expect(model.voteOverlay.isEmpty)
    }

    @Test func failedVoteShowsErrorAndKeepsState() async {
        let src = FakePostSource()
        src.voteError = .network("不能给自己点赞")
        let model = await ready(src)
        model.upvote(floor: 1)
        await yieldUntil { model.actionError != nil }
        #expect(model.actionError == "不能给自己点赞")
        #expect(!model.comments.first { $0.floor == 1 }!.upvoted)
        #expect(model.pendingVotes.isEmpty)
    }

    @Test func missingCountFallsBackToPagePlusOne() async {
        let src = FakePostSource()
        src.voteResult = nil
        let model = ReaderModel(source: src)
        model.open(postId: 5)
        await yieldUntil { src.waiting == 1 }
        var list = floors(page: 1, upTo: 2)
        list[1].upvotes = 5
        src.complete(postPage(5, page: 1, pageCount: 1, comments: list))
        await yieldUntil { model.phase == .ready }
        model.upvote(floor: 1)
        await yieldUntil { !model.voteOverlay.isEmpty }
        #expect(model.comments.first { $0.floor == 1 }!.upvotes == 6)
    }

    @Test func staleReadOfOtherPageCannotUndoCollect() async {
        let src = FakePostSource()
        let model = ReaderModel(source: src)
        model.open(postId: 5)
        await yieldUntil { src.waiting == 1 }
        src.complete(postPage(5, page: 1, pageCount: 3, comments: floors(page: 1)))
        await yieldUntil { model.phase == .ready }
        model.jumpToLastPage()                                 // 末页读取在收藏之前发出
        await yieldUntil { src.waiting == 1 }
        model.toggleCollected()
        await yieldUntil { model.isCollected }
        model.loadNextPage()                                   // 收藏之后发出的第 2 页先回来
        await yieldUntil { src.waiting == 2 }
        var fresh = postPage(5, page: 2, pageCount: 3, comments: floors(page: 2))
        fresh.collected = true; fresh.collectionCount = 1
        src.complete(fresh, at: 1)
        await yieldUntil { model.loadedPages[2] != nil }
        src.complete(postPage(5, page: 3, pageCount: 3, comments: floors(page: 3, upTo: 25)), at: 0)   // 旧的末页晚到
        await yieldUntil { model.loadedPages[3] != nil }
        #expect(model.isCollected && model.collectionCount == 1)
        // 之后在网页端取消了收藏：刷新读到的新状态要被采用
        model.refresh()
        for page in 1...3 {
            await yieldUntil { src.waiting == 1 }
            var p = postPage(5, page: page, pageCount: 3, comments: floors(page: page, upTo: page == 3 ? 25 : .max))
            p.collected = false; p.collectionCount = 0
            src.complete(p)
        }
        await yieldUntil { !model.isCollected }
        #expect(model.collectionCount == 0)
    }

    @Test func missingCountAfterRefreshAlreadyShowedVoteIsNotDoubled() async {
        let src = FakePostSource()
        src.voteResult = nil
        src.voteGate = Gate()
        let model = ReaderModel(source: src)
        model.open(postId: 5)
        await yieldUntil { src.waiting == 1 }
        var list = floors(page: 1, upTo: 2)
        list[1].upvotes = 5
        src.complete(postPage(5, page: 1, pageCount: 1, comments: list))
        await yieldUntil { model.phase == .ready }
        model.upvote(floor: 1)
        await yieldUntil { src.voteGate!.waiting == 1 }
        model.refresh()                                  // 写已生效，刷新先回来
        await yieldUntil { src.waiting == 1 }
        list[1].upvotes = 6; list[1].upvoted = true
        src.complete(postPage(5, page: 1, pageCount: 1, comments: list))
        await yieldUntil { model.loadedPages[1]?[1].upvoted == true }
        src.voteGate!.openNext()                         // 写响应没带 current
        await yieldUntil { !model.voteOverlay.isEmpty }
        #expect(model.comments.first { $0.floor == 1 }!.upvotes == 6)
    }

    @Test func collectToggleUsesOverlayAndSequence() async {
        let src = FakePostSource()
        let model = await ready(src)
        #expect(!model.isCollected)
        model.toggleCollected()
        await yieldUntil { !model.isCollecting }
        #expect(model.isCollected && model.collectionCount == 1)
        model.toggleCollected()
        await yieldUntil { !model.isCollecting && !model.isCollected }
        #expect(model.collectionCount == 0)
        #expect(src.collectCalls == [true, false])
    }
}
