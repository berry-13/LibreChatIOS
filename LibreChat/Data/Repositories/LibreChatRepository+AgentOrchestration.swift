import Foundation
import LibreChatDomain
import LibreChatProtocol

extension LibreChatRepository {
    func agentOrchestration(id: AgentID) async throws -> AgentOrchestration {
        _ = try activeAccountID()
        return AgentOrchestration.from(agent: try await runtime.restClient.send(LibreChatAgentToolsAPI.agent(id: id)))
    }

    func agentOrchestrationConfig() async throws -> AgentOrchestrationConfig {
        _ = try activeAccountID()
        return AgentOrchestrationConfig.from(endpoints: try await runtime.restClient.send(LibreChatAgentToolsAPI.endpoints()))
    }

    func agentHandoffTargets() async throws -> [AgentReference] {
        _ = try activeAccountID()
        return LibreChatAgentOrchestrationAPI.handoffTargets(from: try await runtime.restClient.send(LibreChatAgentOrchestrationAPI.handoffTargets()))
    }

    /// Every agent the user can see, for naming and picking collaborators,
    /// as the web's agents map holds them.
    func agentReferences() async throws -> [AgentReference] {
        var references: [AgentReference] = []
        var cursor: String?
        repeat {
            let page = try await agents(search: nil, cursor: cursor, limit: 100)
            references += page.agents.map { AgentReference(id: $0.id.rawValue, name: $0.name) }
            cursor = page.nextCursor
        } while cursor != nil && references.count < 1_000
        return references
    }

    /// Saves what changed and answers with the server's copy.
    func updateAgentOrchestration(id: AgentID, from original: AgentOrchestration, to edited: AgentOrchestration) async throws -> AgentOrchestration {
        let body = edited.changes(since: original)
        guard !body.isEmpty else { return original }
        let operationID = try beginAgentMutation(id: id)
        defer { finishAgentMutation(id: id, operationID: operationID) }
        let value = try await runtime.restClient.send(LibreChatAgentOrchestrationAPI.update(agentID: id, body: body))
        return AgentOrchestration.from(agent: value)
    }
}

/// An action's background switch: the tools it covers and whether it is on.
struct AgentActionBackgroundState: Equatable {
    let toolIds: [String]
    let isEnabled: Bool
}

extension LibreChatRepository {
    /// Nil when the deployment does not offer background tools or the action
    /// has no operation the switch could cover.
    func agentActionBackground(agentID: AgentID, action: AgentAction) async throws -> AgentActionBackgroundState? {
        _ = try activeAccountID()
        let endpoints = try await runtime.restClient.send(LibreChatAgentToolsAPI.endpoints())
        let capabilities = (endpoints.objectValue?["agents"]?.objectValue?["capabilities"]?.arrayValue ?? []).compactMap(\.stringValue)
        guard capabilities.contains("run_in_background") else { return nil }
        return try await actionBackgroundState(agentID: agentID, action: action).state
    }

    /// Reads the agent's options again just before writing, so the change
    /// lands on what the server holds now.
    func setAgentActionBackground(agentID: AgentID, action: AgentAction, enabled: Bool) async throws -> AgentActionBackgroundState? {
        let current = try await actionBackgroundState(agentID: agentID, action: action)
        guard let state = current.state else { return nil }
        let options = AgentActionBackground.setting(enabled, for: state.toolIds, in: current.options)
        let operationID = try beginAgentMutation(id: agentID)
        defer { finishAgentMutation(id: agentID, operationID: operationID) }
        let saved = try await runtime.restClient.send(LibreChatAgentOrchestrationAPI.update(agentID: agentID, body: ["tool_options": .object(options)]))
        let savedOptions = saved.objectValue?["tool_options"]?.objectValue ?? options
        return AgentActionBackgroundState(toolIds: state.toolIds, isEnabled: AgentActionBackground.isEnabled(state.toolIds, options: savedOptions))
    }

    private func actionBackgroundState(agentID: AgentID, action: AgentAction) async throws -> (state: AgentActionBackgroundState?, options: [String: JSONValue]) {
        let agent = try await runtime.restClient.send(LibreChatAgentToolsAPI.agent(id: agentID)).objectValue ?? [:]
        let options = agent["tool_options"]?.objectValue ?? [:]
        let toolIds = AgentActionBackground.toolIds(
            for: action,
            agentActions: (agent["actions"]?.arrayValue ?? []).compactMap(\.stringValue),
            agentTools: (agent["tools"]?.arrayValue ?? []).compactMap(\.stringValue)
        )
        guard !toolIds.isEmpty else { return (nil, options) }
        return (AgentActionBackgroundState(toolIds: toolIds, isEnabled: AgentActionBackground.isEnabled(toolIds, options: options)), options)
    }
}
