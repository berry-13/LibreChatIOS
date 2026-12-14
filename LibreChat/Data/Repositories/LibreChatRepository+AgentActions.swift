import Foundation
import LibreChatDomain
import LibreChatProtocol

extension LibreChatRepository {
    func agentActions(agentID: AgentID) async throws -> [AgentAction] {
        _ = try activeAccountID()
        let value = try await runtime.restClient.send(LibreChatAgentActionsAPI.list())
        return LibreChatAgentActions.actions(from: value, agentID: agentID)
    }

    func agentActionsEnabled() async throws -> Bool {
        _ = try activeAccountID()
        let endpoints = try await runtime.restClient.send(LibreChatAgentToolsAPI.endpoints())
        return LibreChatAgentActions.actionsEnabled(endpoints: endpoints)
    }

    /// Saves the spec's functions and metadata. Answers the agent's tools as
    /// the server now has them, and the saved action.
    func saveAgentAction(
        agentID: AgentID,
        actionID: String?,
        metadata: [String: JSONValue],
        functions: [OpenAPIValue]
    ) async throws -> (tools: [String], action: AgentAction?) {
        let operationID = try beginAgentMutation(id: agentID)
        defer { finishAgentMutation(id: agentID, operationID: operationID) }
        let value = try await runtime.restClient.send(LibreChatAgentActionsAPI.save(
            agentID: agentID,
            actionID: actionID,
            metadata: metadata,
            functions: functions
        ))
        return LibreChatAgentActions.saved(from: value)
    }

    /// Deletes the action, then answers the agent's tools as the server now
    /// has them, or nil when they could not be read back.
    func deleteAgentAction(agentID: AgentID, actionID: String) async throws -> [String]? {
        let operationID = try beginAgentMutation(id: agentID)
        defer { finishAgentMutation(id: agentID, operationID: operationID) }
        _ = try await runtime.restClient.send(LibreChatAgentActionsAPI.delete(agentID: agentID, actionID: actionID))
        let agent = try? await runtime.restClient.send(LibreChatAgentToolsAPI.agent(id: agentID))
        return agent.map(LibreChatAgentTools.tools(fromAgent:))
    }
}
