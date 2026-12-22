import Foundation
import Testing
@testable import LibreChatProtocol

struct ResponseReviewTests {
    private func view(_ extra: String = "") throws -> ResponseReview {
        let json = """
        {"responseId":"resp_1","status":"in_progress","oauth":[],"canSubmitDecision":true,
         "pendingAction":{"actionId":"a","expiresAt":20000,
         "payload":{"type":"ask_user_question","question":{"question":"Which day?"}}}\(extra)}
        """
        return try JSONDecoder().decode(ResponseReview.self, from: Data(json.utf8))
    }

    @Test func linksAreRestrictedToTheConfiguredServer() throws {
        let server = try #require(URL(string: "https://example.org/chat/"))
        let path = "/chat/responses/resp_1/review"
        #expect(ResponseReview.identifier("https://example.org" + path, server: server) == "resp_1")
        #expect(ResponseReview.identifier(" resp_1 ", server: server) == "resp_1")
        for bad in ["https://other.example" + path, "http://example.org" + path,
                    "https://example.org:8443" + path, "https://user@example.org" + path,
                    "https://example.org/chat2/responses/resp_1/review",
                    "https://example.org/chat/responses/a%2Fb/review", "..", "a/b", ""] {
            #expect(ResponseReview.identifier(bad, server: server) == nil)
        }
    }

    @Test func decisionsExpireAndCannotReplaceSavedIntent() throws {
        let review = try view(#","pendingDecision":{"intentId":"i","decision":{"actionId":"a","answer":"Monday"}}"#)
        let now = Date(timeIntervalSince1970: 19)
        let saved = try #require(review.pendingDecision?.decision)
        let post = try review.decision(saved, now: now)
        #expect(post.pathComponents == ["api", "agents", "responses", "resp_1", "review"])
        #expect(post.retryPolicy == .never)
        #expect(try JSONDecoder().decode(JSONValue.self, from: #require(post.body)) == saved)
        #expect(throws: LibreChatProtocolError.invalidResponse) {
            try review.decision(saved, now: Date(timeIntervalSince1970: 20))
        }
        #expect(throws: LibreChatProtocolError.invalidResponse) {
            try review.decision(.object(["actionId": .string("a"), "answer": .string("Tuesday")]), now: now)
        }
        let receipt: JSONValue = .object(["responseId": .string("resp_1"), "actionId": .string("a"),
                                         "intentId": .string("i"), "status": .string("queued")])
        #expect(review.accepts(receipt, cancel: false))
        #expect(!review.accepts(receipt, cancel: true))
        #expect(!review.accepts(.object(["responseId": .string("resp_1"), "actionId": .string("a"),
                                        "intentId": .string("another"), "status": .string("queued")]), cancel: false))
    }

    @Test func recoveryDisablesApprovalsButAllowsOwnerCancellation() throws {
        let review = try view(#","recovery":"execution_state_unavailable""#)
        #expect(review.interaction(now: Date(timeIntervalSince1970: 1)) == nil)
        #expect(try review.cancel().path == "api/agents/responses/resp_1/cancel")
        #expect(review.accepts(.object(["id": .string("resp_1"), "status": .string("cancelled")]), cancel: true))
        #expect(!review.accepts(.object(["id": .string("other"), "status": .string("cancelled")]), cancel: true))
    }
}
