import Testing
import Foundation
@testable import NodeDesk

@Suite struct ModelDecodingTests {
    private func decode<T: Decodable>(_ type: T.Type, _ fixture: String) throws -> T {
        try JSONDecoder().decode(T.self, from: Fixture.data("api/" + fixture))
    }

    @Test func unreadCountFillsAll() throws {
        let u = try decode(UnreadEnvelope.self, "unread-count.json").unreadCount
        #expect(u == UnreadCounts(message: 2, atMe: 1, reply: 3, all: 6))
        let empty = try JSONDecoder().decode(UnreadCounts.self, from: Data("{}".utf8))
        #expect(empty == .zero)
    }

    @Test func notificationsDecodeWithFlexibleBools() throws {
        let replies = try decode(NotificationList.self, "reply-to-me.json").data
        #expect(replies.count == 1)
        #expect(replies[0].viewed == false)
        #expect(replies[0].floor_id == 12)
        #expect(replies[0].post_id == 1130443)
        let mentions = try decode(NotificationList.self, "at-me.json").data
        #expect(mentions[0].viewed == true)
        #expect(mentions[0].comment_id == nil)
    }

    @Test func conversationsDecode() throws {
        let list = try decode(ConversationList.self, "message-list.json").msgArray
        #expect(list.count == 1)
        #expect(list[0].peer(me: 200) == (100, "user1"))
        let history = try decode(ConversationHistory.self, "message-with.json")
        #expect(history.talkTo.member_id == 100)
        #expect(history.msgArray.map(\.viewed) == [true, false])
        #expect(history.msgArray.allSatisfy { $0.is_markdown })
    }

    @Test func missingListsDefaultToEmptyOnlyAfterSuccess() throws {
        let n = try JSONDecoder().decode(NotificationList.self, from: Data("{\"success\":true}".utf8))
        #expect(n.data.isEmpty)
        let c = try JSONDecoder().decode(ConversationList.self, from: Data("{\"success\":true}".utf8))
        #expect(c.msgArray.isEmpty)
    }

    @Test func failureEnvelope() throws {
        let r = try decode(ActionResult.self, "action-fail.json")
        #expect(r.success == false)
        #expect(r.message == "内容过短")
    }
}
