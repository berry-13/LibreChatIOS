import Foundation
import LibreChatDomain
import Testing
@testable import LibreChatProtocol

/// The web's approval mode derivation: which modes the composer offers for a
/// chat, which one it shows, and which one a send carries.
struct CodeApprovalContractTests {
    private let endpoints = try! JSONDecoder().decode(JSONValue.self, from: Data(#"""
    {"agents": {"capabilities": ["execute_code", "subagents"], "statefulCodeSessions": {
      "approvalsEnabled": true, "approvalModes": ["ask", "acceptEdits", "fullAccess", "later"],
      "environments": [
        {"id": "vm", "name": "VM", "type": "attached", "default": true,
         "configSchema": {"permissions": {
           "fileWrite": {"allowed": ["allow", "ask"], "default": "ask"},
           "commandExecution": {"allowed": ["ask", "deny"], "default": "ask"}}},
         "settings": {"permissions": {"fileWrite": "allow"}}},
        {"id": "cloud", "name": "Cloud", "type": "managed"}]}}}
    """#.utf8))

    private func agent(_ json: String) throws -> CodeRoutingAgent {
        try #require(LibreChatCodeApprovalAPI.routingAgent(JSONDecoder().decode(JSONValue.self, from: Data(json.utf8))))
    }

    @Test func modesFollowTheMachinePolicyAndTheReachableAgents() throws {
        let config = try #require(LibreChatCodeApprovalAPI.config(endpoints: endpoints))
        #expect(config.approvalModes == [.ask, .acceptEdits, .fullAccess])
        let coder = try agent(#"{"id": "agent_a", "stateful_code_sessions": true, "tools": ["execute_code"], "subagents": {"enabled": true, "agent_ids": ["agent_b"]}}"#)
        let helper = try agent(#"{"id": "agent_b", "tools": []}"#)

        let reachable = CodeApprovalRules.reachableAgents(roots: [coder], expectedRootIds: ["agent_a"], lookup: ["agent_b": helper], capabilities: LibreChatCodeApprovalAPI.capabilities(endpoints: endpoints))
        #expect(reachable.agents.map(\.id) == ["agent_a", "agent_b"] && reachable.complete)

        // Commands may never run unasked on this machine, so Full access is withheld.
        var state = CodeApprovalRules.state(isAgentsEndpoint: true, decision: nil, config: config, reachable: reachable, preferred: .fullAccess)
        #expect(state.available && state.modes == [.ask, .acceptEdits] && state.selected == .ask)
        // A stored pick the policy allows is shown and sent; a turn without a workspace sends `ask`.
        state = CodeApprovalRules.state(isAgentsEndpoint: true, decision: ConversationCodeDecision(approvalMode: .acceptEdits), config: config, reachable: reachable, preferred: nil)
        #expect(state.selected == .acceptEdits)
        #expect(state.submitted(requested: .acceptEdits, withoutAttached: false) == .acceptEdits)
        #expect(state.submitted(requested: .acceptEdits, withoutAttached: true) == .ask)

        // A subagent that could not be read leaves the graph incomplete; a chat without an
        // attached machine, or a deployment without approvals, offers nothing.
        #expect(!CodeApprovalRules.reachableAgents(roots: [coder], expectedRootIds: ["agent_a"], lookup: [:], capabilities: nil).complete)
        let detached = CodeApprovalRules.state(isAgentsEndpoint: true, decision: ConversationCodeDecision(environmentMode: "without_attached"), config: config, reachable: reachable, preferred: nil)
        #expect(!detached.available && detached.selected == .ask)
        var off = config
        off.approvalsEnabled = false
        #expect(CodeApprovalRules.state(isAgentsEndpoint: true, decision: nil, config: off, reachable: reachable, preferred: nil).selected == nil)
    }

    @Test func conversationCarriesItsDecision() throws {
        let json = #"{"conversationId": "c", "codeApprovalMode": "fullAccess", "codeEnvironmentMode": "attached", "codeWorkspaces": [{"environmentId": "vm", "workspaceId": "w1", "agentIds": ["agent_a"]}]}"#
        let conversation = try JSONDecoder().decode(LibreChatConversationDTO.self, from: Data(json.utf8)).domainModel()
        #expect(conversation.code?.approvalMode == .fullAccess)
        #expect(conversation.code?.workspaces?.first?.agentIds == ["agent_a"])
        let request = try LibreChatCodeApprovalAPI.setMode(conversationID: "c", mode: .acceptEdits)
        #expect(request.pathComponents == ["api", "convos", "c", "code-approval-mode"])
    }
}
