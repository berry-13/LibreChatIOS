import Foundation
import LibreChatDomain
import Testing
@testable import LibreChatProtocol

/// The web data service's queued-turn routes and its failure classification.
struct QueuedTurnsContractTests {
    private func response(_ status: Int, _ body: String) -> HTTPResponse {
        HTTPResponse(data: Data(body.utf8), statusCode: status, headers: [:], finalURL: URL(string: "https://chat.test")!)
    }

    @Test func requestsAndFailuresMatchTheWeb() throws {
        let plain = try LibreChatQueuedTurnsAPI.enqueue(QueuedTurnRequest(
            conversationID: "c", parentMessageID: "p", clientRequestID: "r", text: "next", expectedPredecessorCreatedAt: 42
        ))
        #expect(plain.pathComponents == ["api", "agents", "chat", "queued-turns"])
        let body = try JSONDecoder().decode(JSONValue.self, from: try #require(plain.body)).objectValue
        #expect(body?["expectedPredecessorCreatedAt"] == .number(42))
        #expect(body?["priority"] == nil && body?["files"] == nil)

        let attachment = try LibreChatQueuedTurnsAPI.enqueue(QueuedTurnRequest(
            conversationID: "c", parentMessageID: "p", clientRequestID: "r", text: "read",
            files: [QueuedTurnFileReference(fileID: "server-file")]
        ))
        let payload = try JSONDecoder().decode(JSONValue.self, from: try #require(attachment.body))
        #expect(payload.objectValue?["files"] == .array([.object(["file_id": .string("server-file")])]))

        let reasoning = try #require(ReasoningOverride(key: .effort, value: .level("high")))
        let versioned = try LibreChatQueuedTurnsAPI.enqueue(QueuedTurnRequest(
            conversationID: "c", parentMessageID: "p", clientRequestID: "r", text: "next", reasoningOverride: reasoning
        ))
        #expect(versioned.pathComponents?.last == "v3")

        let list = LibreChatQueuedTurnsAPI.list(conversationID: "c", clientRequestIDs: ["a", "b", "a"])
        #expect(list.queryItems.map(\.value) == ["c", "a", "b"])

        #expect(LibreChatQueuedTurnsAPI.failure(status: 404, code: nil) == .unsupported)
        #expect(LibreChatQueuedTurnsAPI.failure(status: 501, code: "QUEUED_TURN_PRIORITY_UNSUPPORTED") == .unsupported)
        #expect(LibreChatQueuedTurnsAPI.failure(status: 404, code: "QUEUED_TURN_NOT_FOUND") == .rejected(code: "QUEUED_TURN_NOT_FOUND", message: nil))
        #expect(LibreChatQueuedTurnsAPI.failure(status: 408, code: nil) == .uncertain)
        #expect(LibreChatQueuedTurnsAPI.failure(status: 502, code: nil) == .uncertain)
    }

    @Test func receiptsDecodeAndIncompleteRowsAreDropped() throws {
        let listed = try LibreChatQueuedTurnsAPI.listed(from: response(200, #"""
        {"revision": 3, "capability": {"supported": true, "durability": "durable", "protocolVersion": 2},
         "queuedTurns": [
          {"queuedTurnId": "q1", "clientRequestId": "r1", "conversationId": "c", "parentMessageId": "p", "text": "hi",
           "files": [{"file_id":"server-file"}], "status": "claimed", "revision": 1, "position": 0, "generationCreatedAt": 1700, "failure": {"code": "ADMISSION_INDETERMINATE"},
           "steer": {"steerId": "s", "clientSteerId": "cs", "owned": true}, "createdAt": "t", "updatedAt": "t"},
          {"queuedTurnId": "q2", "clientRequestId": "r2", "conversationId": "c", "text": "no parent",
           "status": "queued", "revision": 2, "createdAt": "t", "updatedAt": "t"}
         ]}
        """#))
        #expect(listed.revision == 3)
        #expect(listed.capability == .supported(durable: true, protocolVersion: 2))
        #expect(listed.receipts.map(\.queuedTurnID) == ["q1"])
        let receipt = try #require(listed.receipts.first)
        #expect(receipt.fileIDs == ["server-file"])
        #expect(receipt.generationCreatedAt == 1700 && receipt.steer?.owned == true)
        #expect(!receipt.isSettling)

        #expect(throws: QueuedTurnFailure.unsupported) {
            try LibreChatQueuedTurnsAPI.enqueued(from: response(501, #"{"code": "QUEUED_TURNS_UNSUPPORTED"}"#))
        }
        #expect(throws: QueuedTurnFailure.rejected(code: "QUEUED_TURN_LIMIT", message: "Queue is full")) {
            try LibreChatQueuedTurnsAPI.enqueued(from: response(429, #"{"code": "QUEUED_TURN_LIMIT", "message": "Queue is full"}"#))
        }
    }
}
