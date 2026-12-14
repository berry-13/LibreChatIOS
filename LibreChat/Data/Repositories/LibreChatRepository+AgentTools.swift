import Foundation
import LibreChatDomain
import LibreChatProtocol

extension LibreChatRepository {
    func agentToolCatalog() async throws -> [AgentToolPlugin] {
        _ = try activeAccountID()
        let value = try await runtime.restClient.send(LibreChatAgentToolsAPI.catalog())
        return LibreChatAgentTools.plugins(from: value, baseURL: profile.baseURL)
    }

    func agentTools(id: AgentID) async throws -> AgentToolSelection {
        _ = try activeAccountID()
        let value = try await runtime.restClient.send(LibreChatAgentToolsAPI.agent(id: id))
        return AgentToolSelection(tools: LibreChatAgentTools.tools(fromAgent: value))
    }

    /// Saves the whole list. The server drops tools the user may not use, so
    /// the saved list is what it answers with.
    func updateAgentTools(id: AgentID, tools: [String]) async throws -> AgentToolSelection {
        let operationID = try beginAgentMutation(id: id)
        defer { finishAgentMutation(id: id, operationID: operationID) }
        let value = try await runtime.restClient.send(LibreChatAgentToolsAPI.updateTools(agentID: id, tools: tools))
        return AgentToolSelection(tools: LibreChatAgentTools.tools(fromAgent: value))
    }

    func saveAgentToolCredentials(pluginKey: String, values: [String: String]) async throws {
        _ = try activeAccountID()
        _ = try await runtime.restClient.send(
            LibreChatAgentToolsAPI.saveCredentials(pluginKey: pluginKey, values: values)
        )
    }
}
