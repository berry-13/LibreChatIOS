import Foundation
import LibreChatDomain
import Testing
@testable import LibreChatProtocol

struct CompactionContractTests {
    @Test func queuedCompactionNamesTheRunningResponse() throws {
        let request = try LibreChatCompactionAPI.queue(
            conversationID: ConversationID(rawValue: "c1"),
            generationCreatedAt: 1_765_000_000_123
        )
        #expect(request.method == .post)
        #expect(request.path == "api/agents/chat/compact")
        let body = try #require(request.body)
        let json = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
        #expect(json["conversationId"] as? String == "c1")
        #expect((json["generationCreatedAt"] as? NSNumber)?.int64Value == 1_765_000_000_123)
    }

    @Test func compactionIsOfferedOnlyWhenAdvertised() throws {
        let detector = CapabilityDetector()
        let both = try JSONDecoder().decode(
            StartupConfigDTO.self,
            from: Data(#"{"compactionEnabled":true,"queuedCompactionEnabled":true}"#.utf8)
        )
        let queuedOnly = try JSONDecoder().decode(
            StartupConfigDTO.self,
            from: Data(#"{"queuedCompactionEnabled":true}"#.utf8)
        )
        let enabled = detector.detect(startup: both, authenticated: true).capabilities
        #expect(enabled.supportsCompaction == true)
        #expect(enabled.supportsQueuedCompaction == true)
        // An older server that does not advertise compaction must not receive it.
        let older = detector.detect(startup: queuedOnly, authenticated: true).capabilities
        #expect(older.supportsCompaction == false)
        #expect(older.supportsQueuedCompaction == false)
    }
}
