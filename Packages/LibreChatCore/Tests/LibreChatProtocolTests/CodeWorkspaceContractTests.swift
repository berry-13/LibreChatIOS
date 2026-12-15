import Foundation
import LibreChatDomain
import Testing
@testable import LibreChatProtocol

/// The web's workspace derivation: which machines a chat's agents need, what
/// the reader must pick, and the decision a send or a transition carries.
struct CodeWorkspaceContractTests {
    private let config = CodeSessionsConfig(
        allowEnvironmentSelection: true,
        environments: [
            PublicCodeEnvironment(id: "laptop", name: "Laptop", type: "attached", isDefault: true),
            PublicCodeEnvironment(id: "server", name: "Server", type: "attached"),
        ]
    )
    private let capabilities = ["execute_code", "stateful_code_sessions", "subagents"]
    private let decisions = CodeWorkspaceProtocol(decisionVersion: 1, moveVersion: 1, transitionVersion: 2, recoveryVersion: 1, inheritanceVersion: 1)

    private func ready(_ id: String, _ workspaces: [String]) -> CodeEnvironmentStatusSnapshot {
        CodeEnvironmentStatusSnapshot(status: CodeEnvironmentStatus(environmentId: id, status: .ready, workspaces: workspaces.map { CodeWorkspaceDescriptor(id: $0) }))
    }

    private func inputs(conversationId: String? = nil, decision: ConversationCodeDecision? = nil, agent: CodeRoutingAgent, agents: [String: CodeRoutingAgent] = [:], statuses: [String: CodeEnvironmentStatusSnapshot]) -> CodeWorkspaceInputs {
        CodeWorkspaceInputs(
            conversationId: conversationId,
            isAgentsConversation: true,
            decision: decision,
            agentId: agent.id,
            primaryAgent: agent,
            agents: agents,
            config: config,
            protocolSupport: decisions,
            capabilities: capabilities,
            statuses: statuses
        )
    }

    @Test func aNewChatWaitsForTheReaderToPickAWorkspace() throws {
        let coder = CodeRoutingAgent(id: "agent_coder", statefulCodeSessions: true, tools: ["execute_code"])
        var derivation = CodeWorkspaceRules.derive(inputs(agent: coder, statuses: ["laptop": ready("laptop", ["api", "web"])]))
        #expect(derivation.required && derivation.visible && derivation.state == .choose)
        #expect(derivation.environments.map(\.id) == ["laptop"])
        // Nothing picked yet: the send carries an explicit "without", never a guess.
        #expect(derivation.resolveSubmission(nil) == CodeWorkspaceSubmission(mode: .withoutAttached))

        // Picking a workspace attaches the chat.
        let pick = [CodeWorkspaceSelection(environmentId: "laptop", workspaceId: "web")]
        #expect(derivation.resolveSubmission(pick, mode: .attached) == CodeWorkspaceSubmission(mode: .attached, workspaces: pick))
        // A workspace the worker no longer offers is never sent.
        #expect(derivation.resolveSubmission([CodeWorkspaceSelection(environmentId: "laptop", workspaceId: "gone")], mode: .attached) == nil)

        // A sole workspace is chosen for the reader.
        derivation = CodeWorkspaceRules.derive(inputs(agent: coder, statuses: ["laptop": ready("laptop", ["api"])]))
        #expect(derivation.state == .ready && derivation.selections == [CodeWorkspaceSelection(environmentId: "laptop", workspaceId: "api")])
    }

    @Test func aSavedChatWhoseWorkspaceDisappearedOffersAMove() throws {
        let coder = CodeRoutingAgent(id: "agent_coder", statefulCodeSessions: true, tools: ["execute_code"])
        let sealed = [CodeWorkspaceSelection(environmentId: "laptop", workspaceId: "old")]
        let decision = ConversationCodeDecision(environmentMode: "attached", workspaces: sealed)
        let derivation = CodeWorkspaceRules.derive(inputs(conversationId: "convo", decision: decision, agent: coder, statuses: ["laptop": ready("laptop", ["api", "web"])]))
        #expect(derivation.locked && !derivation.canSubmit)
        #expect(derivation.state == .relocatable)
        let transition = try #require(derivation.transition)
        #expect(transition.kind == .move && transition.from == sealed && transition.detachable)
        #expect(transition.targets.map(\.id) == ["laptop"])
        #expect(transition.text.label == "Recover workspace")
        // The recovery waits for a workspace on every target, then replaces the decision whole.
        #expect(CodeWorkspaceRules.transitionProposal(transition, choices: [:]) == nil)
        let web = CodeWorkspaceSelection(environmentId: "laptop", workspaceId: "web")
        #expect(CodeWorkspaceRules.transitionProposal(transition, choices: ["laptop": web]) == [web])

        let request = try LibreChatCodeWorkspaceAPI.replaceDecision(conversationID: "convo", from: sealed, to: [CodeWorkspaceSelection(environmentId: "laptop", workspaceId: "web")])
        #expect(request.method == .patch && request.path == "api/code-environments/conversations/convo/decision")
        let body = try JSONDecoder().decode(JSONValue.self, from: #require(request.body))
        #expect(body.objectValue?["to"]?.arrayValue?.first?.objectValue?["workspaceId"]?.stringValue == "web")
        #expect(body.objectValue?["from"]?.arrayValue?.first?.objectValue?["agentIds"] == nil)
    }

    @Test func aSubagentFollowsItsParentsMachine() throws {
        let parent = CodeRoutingAgent(id: "agent_parent", statefulCodeSessions: true, tools: ["execute_code"], subagents: .init(enabled: true, agentIds: ["agent_child"]))
        // The child defaults to the server but its author allows the laptop too.
        let child = CodeRoutingAgent(id: "agent_child", statefulCodeSessions: true, tools: ["execute_code"], codeEnvironmentId: "server", codeEnvironmentIds: ["laptop"])
        let statuses = ["laptop": ready("laptop", ["api"]), "server": ready("server", ["main"])]
        let derivation = CodeWorkspaceRules.derive(inputs(agent: parent, agents: ["agent_child": child], statuses: statuses))
        #expect(derivation.environments.map(\.id) == ["laptop"])
        #expect(derivation.resolveSubmission(derivation.selections)?.workspaces == [CodeWorkspaceSelection(environmentId: "laptop", workspaceId: "api")])
    }

    @Test func pickingAnotherMachineMovesTheAgentThere() throws {
        // The author allows this agent on the server as well as its laptop default.
        let coder = CodeRoutingAgent(id: "agent_coder", statefulCodeSessions: true, tools: ["execute_code"], codeEnvironmentId: "laptop", codeEnvironmentIds: ["server"])
        let statuses = ["laptop": ready("laptop", ["api"]), "server": ready("server", ["main"])]
        let draft = CodeWorkspaceRules.derive(inputs(agent: coder, statuses: statuses))
        #expect(draft.machineOptions?.map(\.id) == ["laptop", "server"])

        let picks = CodeWorkspaceRules.pick(CodeWorkspaceSelection(environmentId: "server", workspaceId: "main"), current: draft.selections, derivation: draft)
        #expect(picks == [CodeWorkspaceSelection(environmentId: "server", workspaceId: "main", agentIds: ["agent_coder"])])
        let moved = CodeWorkspaceRules.derive(inputs(decision: ConversationCodeDecision(environmentMode: "attached", workspaces: picks), agent: coder, statuses: statuses))
        #expect(moved.environments.map(\.id) == ["server"] && moved.state == .ready)
        #expect(moved.resolveSubmission(picks, mode: .attached)?.workspaces == picks)
    }

    @Test func aCheckoutModeFollowsTheWorkspaceUntilTheReaderPicksAuto() throws {
        let coder = CodeRoutingAgent(id: "agent_coder", statefulCodeSessions: true, tools: ["execute_code"])
        var setup = inputs(agent: coder, statuses: ["laptop": CodeEnvironmentStatusSnapshot(status: CodeEnvironmentStatus(
            environmentId: "laptop",
            status: .ready,
            workspaces: [CodeWorkspaceDescriptor(id: "api", workspaceInstances: ["git_worktree"]), CodeWorkspaceDescriptor(id: "web")]
        ))])
        setup.config = CodeSessionsConfig(allowEnvironmentSelection: true, environments: [
            PublicCodeEnvironment(id: "laptop", type: "attached", isDefault: true, configSchema: CodeEnvironmentConfigSchema(workspaces: .init(allowCheckoutSelection: true))),
        ])
        let isolated = [CodeWorkspaceSelection(environmentId: "laptop", workspaceId: "api", checkout: "isolated")]
        setup.decision = ConversationCodeDecision(environmentMode: "attached", workspaces: isolated)
        let draft = CodeWorkspaceRules.derive(setup)
        #expect(draft.resolveSubmission(isolated, mode: .attached)?.workspaces == isolated)

        // Another workspace keeps the isolation, and one without worktrees never falls back to shared files.
        let kept = CodeWorkspaceRules.pick(CodeWorkspaceSelection(environmentId: "laptop", workspaceId: "web"), current: isolated, derivation: draft)
        #expect(kept.first?.checkout == "isolated")
        #expect(draft.resolveSubmission(kept, mode: .attached) == nil)

        // Auto clears the override back to the worker's policy.
        let auto = CodeWorkspaceRules.pick(CodeWorkspaceSelection(environmentId: "laptop", workspaceId: "web"), current: isolated, derivation: draft, inheritCheckout: false)
        #expect(auto == [CodeWorkspaceSelection(environmentId: "laptop", workspaceId: "web")])
        #expect(CodeCheckoutMode.options(for: CodeWorkspaceDescriptor(id: "web"), includeAuto: true) == [.auto, .source])
    }
}
