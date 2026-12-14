import Foundation
import LibreChatDomain
import Testing
@testable import LibreChatProtocol

/// The web's trace routes, viewer settings and record payload.
struct TracesContractTests {
    @Test func routesAndSettingsMatchTheWeb() {
        let record = LibreChatTracesAPI.record(conversationID: "c/1", recordID: "r 1", messageID: "m", sourceID: "s")
        #expect(record.pathComponents == ["api", "traces", "c/1", "records", "r 1"])
        #expect(record.queryItems.map(\.name) == ["message", "source"])
        #expect(LibreChatTracesAPI.records(conversationID: "c", cursor: nil).queryItems.isEmpty)
        #expect(!LibreChatTracesAPI.isPersisted("new") && !LibreChatTracesAPI.isPersisted("PENDING"))

        var startup = StartupConfigDTO()
        #expect(LibreChatTracesAPI.settings(from: startup) == TraceViewerSettings())
        startup.interface = .object(["traceViewer": .object(["enabled": .bool(true), "showToolNames": .string("yes")])])
        #expect(LibreChatTracesAPI.settings(from: startup) == TraceViewerSettings(enabled: true))
    }

    @Test func pagesToleratePartialRecords() throws {
        let page = try JSONDecoder().decode(TracePage.self, from: Data(#"""
        {"records": [
          {"id": "r1", "traceId": "t", "messageId": "m1", "parentId": null, "kind": "generation", "role": "model",
           "name": "call", "model": "gpt", "startTime": "2026-12-14T10:00:00.000Z", "endTime": "2026-12-14T10:00:02.000Z",
           "status": "ok", "usage": {"input": 10, "output": 5}, "cost": 0.01},
          {"id": "r2", "traceId": "t", "messageId": "m1", "parentId": "r1", "kind": "future", "role": "future",
           "name": "x", "startTime": "2026-12-14T10:00:01.000Z", "status": "running"}
        ], "nextCursor": "next", "sourceId": "s"}
        """#.utf8))
        #expect(page.records.count == 2 && page.nextCursor == "next")
        #expect(page.records[1].kind == .span && page.records[1].role == nil && page.records[1].status == .running)
        #expect(page.records[0].usage?.input == 10 && page.records[0].cost == 0.01)
    }
}
