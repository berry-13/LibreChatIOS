import Foundation
import LibreChatDomain
import Testing
@testable import LibreChatProtocol

struct SessionActivityContractTests {
    @Test func routesAndShapesMatchTheWeb() throws {
        let id = ConversationID(rawValue: "c1")
        #expect(LibreChatSessionActivityAPI.subagents(conversationID: id).pathComponents
            == ["api", "convos", "c1", "subagents"])
        let messages = LibreChatSessionActivityAPI.threadMessages(conversationID: id, threadID: "t/1", cursor: "x")
        #expect(messages.pathComponents == ["api", "convos", "c1", "subagents", "t/1", "messages"])
        #expect(messages.queryItems.contains(URLQueryItem(name: "cursor", value: "x")))

        // No IDs stops every running task, so the key is left out rather than sent empty.
        let stopAll = try LibreChatSessionActivityAPI.cancelBackgroundTasks(conversationID: id, taskIDs: nil)
        #expect(stopAll.pathComponents == ["api", "convos", "c1", "background-tasks", "cancel"])
        #expect(String(decoding: try #require(stopAll.body), as: UTF8.self) == "{}")

        let index = try JSONDecoder().decode(BackgroundTaskIndexDTO.self, from: Data("""
        {"conversationId":"c1","cancellable":true,"complete":true,"tasks":[{"taskId":"k1","toolName":"search",
         "toolCallId":"tc","status":"completed","cancellationRequested":false,"startedAt":"2026-12-14T10:00:00.000Z",
         "delivery":"failed"}]}
        """.utf8))
        #expect(index.tasks.first?.statusLabel == "Completed · Result not delivered")

        let children = try JSONDecoder().decode(ParentSubagentIndexDTO.self, from: Data("""
        {"parentConversationId":"c1","childrenTruncated":false,"children":[{"threadId":"t1","parentMessageId":"m1",
         "subagentType":"researcher","subagentKind":"agent","title":"Find sources","origin":"tool","status":"running",
         "tasks":[],"tasksTruncated":false}]}
        """.utf8))
        #expect(children.children.first?.isActive == true)
    }
}
