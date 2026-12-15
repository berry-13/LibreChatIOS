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
