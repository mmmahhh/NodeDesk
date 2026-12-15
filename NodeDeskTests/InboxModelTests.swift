import Testing
import Foundation
@testable import NodeDesk

@MainActor
final class FakeInboxSource: InboxSource {
    var replyItems: [NotificationItem] = []
    var markError: SiteError?
    var marked: [[Int]] = []
    var markedMessages: [[Int]] = []
    var sent: [String] = []
    var historyJSON = ""
    private var pendingHistory: [CheckedContinuation<ConversationHistory, Error>] = []

    var waitingHistory: Int { pendingHistory.count }

    func notifications(_ kind: NotificationKind) async throws -> [NotificationItem] { replyItems }

    func markViewed(_ kind: NotificationKind, ids: [Int]) async throws {
        if let markError { throw markError }
        marked.append(ids)
    }

    func markAllViewed(_ kind: NotificationKind) async throws {
        if let markError { throw markError }
        marked.append([])
    }

    func conversations() async throws -> [ConversationSummary] { [] }

    func conversation(with uid: Int) async throws -> ConversationHistory {
        try await withCheckedThrowingContinuation { pendingHistory.append($0) }
    }

    func completeHistory(_ index: Int = 0) throws {
        let history: ConversationHistory = try SiteClient.decodeAPI(historyJSON)
        pendingHistory.remove(at: index).resume(returning: history)
    }

    var sendGate: Gate?

    func sendMessage(to uid: Int, content: String) async throws {
        if let sendGate { try await sendGate.wait() }
        sent.append(content)
    }

    func markMessagesViewed(peer uid: Int, ids: [Int]) async throws { markedMessages.append(ids) }
}

@MainActor
@Suite struct InboxModelTests {
    private func items() throws -> [NotificationItem] {
        let list: NotificationList = try SiteClient.decodeAPI(try Fixture.text("api/reply-to-me.json"))
        return list.data
    }

    @Test func markViewedIsOptimisticAndRevertsOnFailure() async throws {
        let src = FakeInboxSource()
        src.replyItems = try items()
        let model = InboxModel(source: src)
        var refreshed = 0
        model.onViewedChange = { refreshed += 1 }
        model.load(.reply)
        await yieldUntil { !model.replies.isEmpty }
        let item = model.replies[0]
        #expect(!item.viewed)

        src.markError = .http(500)
        await model.markViewed(item, kind: .reply)
        #expect(model.replies[0].viewed == false)
        #expect(model.error != nil)
        #expect(refreshed == 0)

        src.markError = nil
        await model.markViewed(item, kind: .reply)
        #expect(model.replies[0].viewed)
        #expect(src.marked == [[item.id]])
        #expect(refreshed == 1)
    }

    @Test func resetDropsLateConversation() async throws {
        let src = FakeInboxSource()
        src.historyJSON = try Fixture.text("api/message-with.json")
        let model = InboxModel(source: src)
        model.openConversation(with: 100)
        await yieldUntil { src.waitingHistory == 1 }
        model.reset()                       // 退出登录
        try src.completeHistory()
        for _ in 0..<20 { await Task.yield() }
        #expect(model.current == nil)
        #expect(model.currentPeer == nil)
        #expect(src.markedMessages.isEmpty)
    }

    @Test func openingConversationMarksPeerMessagesViewed() async throws {
        let src = FakeInboxSource()
        src.historyJSON = try Fixture.text("api/message-with.json")
        let model = InboxModel(source: src)
        model.openConversation(with: 100)
        await yieldUntil { src.waitingHistory == 1 }
        try src.completeHistory()
        await yieldUntil { model.current != nil }
        await yieldUntil { !src.markedMessages.isEmpty }
        let unreadFromPeer = model.current!.msgArray.filter { !$0.viewed && $0.sender_id == 100 }.map(\.id)
        #expect(src.markedMessages == [unreadFromPeer])
    }

    @Test func draftEditedDuringSendIsKept() async throws {
        let src = FakeInboxSource()
        src.sendGate = Gate()
        let model = InboxModel(source: src)
        model.drafts[7] = "first"
        let sending = Task { try await model.send("first", to: 7) }
        await yieldUntil { src.sendGate!.waiting == 1 }
        model.drafts[7] = "second"
        src.sendGate!.openNext()
        try await sending.value
        #expect(src.sent == ["first"])
        #expect(model.drafts[7] == "second")
    }

    @Test func resetClearsDrafts() {
        let model = InboxModel(source: FakeInboxSource())
        model.drafts[1] = "x"
        model.reset()
        #expect(model.drafts.isEmpty)
    }
}
