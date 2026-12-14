import Foundation
import LibreChatDomain
import Testing
@testable import LibreChatProtocol

struct ConversationReadStateContractTests {
    @Test func unreadDotFollowsTheReplyAndItsAcknowledgement() throws {
        let page = try JSONDecoder().decode(LibreChatConversationPageDTO.self, from: Data("""
        {"conversations":[
          {"conversationId":"a","lastResponseAt":"2026-12-14T10:00:00.500Z","lastSeenAt":"2026-12-14T09:00:00.000Z"},
          {"conversationId":"b","lastResponseAt":"2026-12-14T10:00:00.500Z","lastSeenAt":"2026-12-14T10:00:00.500Z"},
          {"conversationId":"c","lastResponseAt":"2026-12-14T10:00:00.500Z"},
          {"conversationId":"d"}
        ]}
        """.utf8)).domainModel()
        #expect(page.conversations.map(\.isUnseen) == [true, false, true, false])
    }

    @Test func seenNamesTheObservedReplyAndUnreadReturnsTheNewStamp() throws {
        let reply = try #require(LibreChatConversationDTO.date("2026-12-14T10:00:00.123Z"))
        let seen = try LibreChatConversationReadStateAPI.markSeen(
            conversationID: ConversationID(rawValue: "a"),
            lastResponseAt: reply
        )
        #expect(seen.path == "api/convos/seen")
        let body = try JSONSerialization.jsonObject(with: try #require(seen.body)) as? [String: [String: String]]
        #expect(body == ["arg": ["conversationId": "a", "lastResponseAt": "2026-12-14T10:00:00.123Z"]])

        let unread = try LibreChatConversationReadStateAPI.markUnread(conversationID: ConversationID(rawValue: "a"))
        #expect(unread.path == "api/convos/unread")
        #expect(unread.retryPolicy == .never)
        let result = try JSONDecoder().decode(UnreadResultDTO.self, from: Data("""
        {"modified":true,"lastResponseAt":"2026-12-14T11:00:00.000Z","isMarkedUnread":true}
        """.utf8))
        #expect(result.responseDate == LibreChatConversationDTO.date("2026-12-14T11:00:00.000Z"))
    }
}
