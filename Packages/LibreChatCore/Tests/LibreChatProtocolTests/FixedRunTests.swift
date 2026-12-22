import Foundation
import LibreChatDomain
import Testing
@testable import LibreChatProtocol

struct FixedRunTests {
    @Test func interruptedStreamRequestsFreshPauseInsteadOfReportingCompletion() throws {
        let signal = try JSONDecoder().decode(JSONValue.self, from: Data(
            #"{"final":true,"reconcile":true,"generationProtocolVersion":2}"#.utf8))
        #expect(FixedRunPause.needsRefresh(signal))
        #expect(!FixedRunPause.needsRefresh(.object(["final": .bool(true)])))
        #expect(!FixedRunPause.needsRefresh(.object(["sync": .bool(true)])))
    }

    @Test func stopMatchesOccurrenceAndExpires() throws {
        let run = try JSONDecoder().decode(ScheduleRunDTO.self, from: Data(#"""
        {"id":"run","conversationId":"chat","scheduleId":"job","scheduledFor":"now","status":"started"}
        """#.utf8))
        let receipt = try JSONDecoder().decode(FixedRunStop.self, from: Data(#"""
        {"conversationId":"chat","paused":false,"stopRef":"sample","expiresAt":10000}
        """#.utf8))
        let request = try receipt.stop(run, now: Date(timeIntervalSince1970: 9))
        #expect(request.retryPolicy == .never)
        #expect(request.pathComponents == ["api", "schedules", "runs", "run", "stop"])
        #expect(request.headers["x-librechat-fixed-stop-token"] != nil)
        #expect(throws: LibreChatProtocolError.invalidResponse) {
            try receipt.stop(run, now: Date(timeIntervalSince1970: 10))
        }
    }

    @Test func pausedQuestionUsesSeparateStreamAndDecisionReferences() throws {
        let pause = try JSONDecoder().decode(FixedRunPause.self, from: Data(#"""
        {"conversationId":"chat","generationCreatedAt":100,"agentId":"agent","actionId":"question",
         "expiresAt":10000,"streamRef":"sample-stream","approvalRef":"sample-action",
         "payload":{"type":"ask_user_question","question":{"question":"Continue?"}}}
        """#.utf8))
        let now = Date(timeIntervalSince1970: 9)
        guard case let .userQuestion(question) = pause.interaction else {
            Issue.record("Missing question")
            return
        }
        #expect(question.prompt == "Continue?")
        let stream = try pause.headers(chat: "chat", approval: false, now: now)
        let approve = try pause.headers(chat: "chat", approval: true, now: now)
        #expect(stream["x-librechat-fixed-approval-token"] == nil)
        #expect(approve["x-librechat-fixed-stream-token"] == nil)
        #expect(throws: LibreChatProtocolError.invalidResponse) {
            try pause.headers(chat: "another", approval: true, now: now)
        }
    }
}
