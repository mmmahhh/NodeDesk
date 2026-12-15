import Foundation
import Testing
@testable import NodeDesk

@MainActor
final class FakeUserSource: UserSource {
    var infoGate: Gate?
    var followCalls: [Bool] = []
    var pagesRequested: [(UserModel.Tab, Int)] = []

    func userInfo(uid: Int) async throws -> UserProfile {
        if let infoGate { try await infoGate.wait() }
        return UserProfile(member_id: uid, member_name: "u\(uid)", rank: 3, coin: 1, stardust: 0, bio: nil,
                           created_at: nil, nPost: 20, nComment: 3, follows: 0, fans: 0, roles: nil, followed: false)
    }

    func userDiscussions(uid: Int, page: Int) async throws -> [UserDiscussion] {
        pagesRequested.append((.posts, page))
        let start = (page - 1) * 15
        return (start..<min(start + 15, 20)).map { UserDiscussion(post_id: uid * 100 + $0, title: "t\($0)", rank: 0) }
    }

    func userComments(uid: Int, page: Int) async throws -> [UserComment] {
        pagesRequested.append((.comments, page))
        return (0..<3).map { UserComment(post_id: $0, floor_id: $0, title: "t", text: "c") }
    }

    func setFollowing(_ follow: Bool, uid: Int) async throws { followCalls.append(follow) }
}

@MainActor
@Suite struct UserModelTests {
    @Test func loadsProfileAndPagesPosts() async {
        let src = FakeUserSource()
        let model = UserModel(source: src)
        model.open(uid: 7)
        await yieldUntil { model.posts.count == 15 }
        #expect(model.profile?.member_name == "u7")
        #expect(model.hasMore(.posts))
        model.loadMore()
        await yieldUntil { model.posts.count == 20 }
        #expect(!model.hasMore(.posts))
        model.loadMore()                                     // 没有更多了
        for _ in 0..<10 { await Task.yield() }
        #expect(src.pagesRequested.filter { $0.0 == .posts }.map(\.1) == [1, 2])
        model.tab = .comments
        await yieldUntil { model.comments.count == 3 }
        #expect(!model.hasMore(.comments))
    }

    @Test func switchingUserDropsStaleProfile() async {
        let src = FakeUserSource()
        src.infoGate = Gate()
        let model = UserModel(source: src)
        model.open(uid: 1)
        await yieldUntil { src.infoGate!.waiting == 1 }
        model.open(uid: 2)
        await yieldUntil { src.infoGate!.waiting == 2 }
        src.infoGate!.openNext()                              // uid 1 的旧结果晚到
        for _ in 0..<10 { await Task.yield() }
        #expect(model.profile == nil)
        src.infoGate!.openNext()
        await yieldUntil { model.profile != nil }
        #expect(model.profile?.member_id == 2)
    }

    @Test func followToggles() async {
        let src = FakeUserSource()
        let model = UserModel(source: src)
        model.open(uid: 7)
        await yieldUntil { model.profile != nil }
        model.toggleFollow()
        await yieldUntil { model.isFollowing == true }
        model.toggleFollow()
        await yieldUntil { model.isFollowing == false }
        #expect(src.followCalls == [true, false])
    }
}
