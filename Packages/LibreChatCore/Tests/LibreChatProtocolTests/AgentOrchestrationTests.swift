import Foundation
import LibreChatDomain
import Testing
@testable import LibreChatProtocol

/// The web builder's subagents and handoffs edits, as the agent update sends them.
struct AgentOrchestrationTests {
    private func reviewTeam() throws -> SubagentGraph {
        let value = try JSONDecoder().decode(JSONValue.self, from: Data(#"""
        {"name":"Review","type":"review","description":"Compare two drafts",
         "agent_ids":["start","one","two","end"],"entry_agent_id":"start","result_agent_id":"end",
         "edges":[{"edgeType":"direct","from":"start","to":["one","two"]},
                  {"edgeType":"direct","from":["one","two"],"to":"end","prompt":"Compare","excludeResults":true}]}
        """#.utf8))
        return try #require(SubagentGraph(value))
    }

    @Test func graphTeamsStayEnabledWhenTheOrdinaryRosterIsTurnedOff() throws {
        let graph = try reviewTeam()
        let config = AgentOrchestrationConfig(subagentsEnabled: true, graphsEnabled: true)
        var settings = AgentOrchestration.Subagents(raw: [
            "enabled": .bool(true), "graphs": .array([graph.payload]), "agent_ids": .array([.string("other")])
        ])
        settings.setEnabled(false, config: config)
        #expect(settings.graphsActive(in: config))
        #expect(!settings.isEnabled)
        settings.setGraphs(settings.graphs, active: false)
        settings.setEnabled(true, config: config)
        #expect(!settings.graphsActive(in: config))
        #expect(settings.agentIds == ["other"])
        #expect(settings.graphs == [graph.payload])
    }

    @Test func branchedTeamsRequireGroupedJoinsAndPromptsAtTheResult() throws {
        var graph = try reviewTeam()
        #expect(graph.validationIssue == nil)
        graph.edges[0].prompt = "Not valid on two destinations"
        #expect(graph.validationIssue != nil)
        graph.edges[0].prompt = ""
        graph.edges[1].from = ["one"]
        var extra = SubagentGraph.Edge()
        extra.from = ["two"]
        extra.to = ["end"]
        graph.edges.append(extra)
        #expect(graph.validationIssue != nil)
        graph.edges.removeLast()
        graph.edges[1].from.append("two")
        let decoded = try #require(SubagentGraph(graph.payload))
        #expect(decoded.validationIssue == nil)
        #expect(decoded.edges.last?.excludeResults == true)
        #expect(decoded.edges.last?.from == ["one", "two"])
    }

    @Test func aCycleOutsideTheEntryPathCannotBeSaved() throws {
        var graph = try reviewTeam()
        graph.edges = [("start", "end"), ("one", "two"), ("two", "one")].map { pair in
            var edge = SubagentGraph.Edge()
            edge.from = [pair.0]
            edge.to = [pair.1]
            return edge
        }
        #expect(graph.validationIssue != nil)
    }

    @Test func combinedToolSaveIncludesGraphAndHandoffChangesWithoutOverwritingOtherFields() throws {
        let graph = try reviewTeam()
        let original = AgentOrchestration(otherEdges: [.object(["edgeType": .string("direct")])])
        var edited = original
        edited.handoffs.append(.init(source: "root", target: "other"))
        edited.subagents.setGraphs([graph.payload], active: true)
        let request = try LibreChatAgentToolsAPI.updateTools(
            agentID: AgentID(rawValue: "root"), tools: ["search"], collaboration: edited.changes(since: original)
        )
        let data = try #require(request.body)
        let body = try JSONDecoder().decode(JSONValue.self, from: data).objectValue
        #expect(body?["edges"]?.arrayValue?.count == 2)
        #expect(body?["subagents"]?.objectValue?["graphs"] == .array([graph.payload]))
        #expect(body?["tools"] == .array([.string("search")]))
        #expect(body?["agent_ids"] == nil)
        edited.subagents.setAgentIds(["review"])
        #expect(edited.subagents.rosterIssue(limit: 10) != nil)
    }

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

    @Test func ownerChoicesAreSentOnlyOnceMade() throws {
        let value = try JSONDecoder().decode(JSONValue.self, from: Data(
            #"{"id":"agent_1","name":"A","tools":["memory"],"allow_parameter_overrides":false}"#.utf8
        ))
        let original = AgentOrchestration.from(agent: value)
        #expect(original.hasMemoryTool)
        #expect(original.changes(since: original).isEmpty)

        var edited = original
        edited.allowCallerInstructions = false
        edited.memoryAccess = "none"
        #expect(edited.changes(since: original) == [
            "allow_caller_instructions": .bool(false), "memory_access": .string("none"),
        ])
        let detail = try JSONDecoder().decode(LibreChatAgentDetailDTO.self, from: Data(
            #"{"id":"agent_1","name":"A","allow_parameter_overrides":false}"#.utf8
        )).domainModel()
        #expect(detail.allowsParameterOverrides == false)
    }
}
