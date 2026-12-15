import Foundation
import Testing
@testable import LibreChatProtocol

/// The web builder's subagents and handoffs edits, as the agent update sends them.
struct AgentOrchestrationTests {
    @Test func editingHandoffsKeepsDirectEdgesAndSendsOnlyWhatChanged() throws {
        let agent = JSONValue.object([
            "recursion_limit": .number(30),
            "edges": .array([
                .object(["from": .string("agent_a"), "to": .string("agent_b"), "edgeType": .string("handoff")]),
                .object(["from": .string("agent_a"), "to": .string("agent_c"), "edgeType": .string("direct")]),
                // Untyped fan-out defaults to direct, as the SDK reads it.
                .object(["from": .string("agent_a"), "to": .array([.string("agent_d"), .string("agent_e")])]),
            ]),
            "subagents": .object([
                "enabled": .bool(true),
                "agent_ids": .array([.string("agent_b")]),
                "graphs": .array([.object(["type": .string("review")])]),
            ]),
        ])
        let original = AgentOrchestration.from(agent: agent)
        #expect(original.handoffs.map(\.target) == ["agent_b"])
        #expect(original.otherEdges.count == 2)
        #expect(original.subagents.allowSelf)

        var edited = original
        edited.handoffs[0].description = "Statistics"
        edited.subagents.setEnabled(false)
        let body = edited.changes(since: original)

        // The step limit and chain are untouched, so they are not sent.
        #expect(Set(body.keys) == ["edges", "subagents"])
        let edges = try #require(body["edges"]?.arrayValue)
        #expect(edges.count == 3)
        #expect(edges.last?.objectValue?["description"]?.stringValue == "Statistics")
        // Turning subagents off keeps the roster and graphs with an explicit flag.
        let subagents = try #require(body["subagents"]?.objectValue)
        #expect(subagents["enabled"]?.boolValue == false)
        #expect(subagents["agent_ids"]?.arrayValue?.count == 1)
        #expect(subagents["graphs"] != nil)
    }
}
