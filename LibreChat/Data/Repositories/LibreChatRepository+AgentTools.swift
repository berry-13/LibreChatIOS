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
        return LibreChatAgentTools.selection(fromAgent: value)
    }

    /// Built-ins this deployment and the user's role allow on an agent.
    func availableAgentCapabilities() async throws -> [AgentCapability] {
        _ = try activeAccountID()
        let endpoints = try await runtime.restClient.send(LibreChatAgentToolsAPI.endpoints())
        // An unreadable role offers no permission-gated capability.
        var role: JSONValue?
        if let roleName = activeUserRole?.trimmingCharacters(in: .whitespacesAndNewlines), !roleName.isEmpty {
            role = try? await runtime.restClient.send(APIRequest<JSONValue>(
                path: "api/roles/\(roleName)",
                pathComponents: ["api", "roles", roleName]
            ))
        }
        return LibreChatAgentTools.availableCapabilities(endpoints: endpoints, role: role)
    }

    /// Saves the whole list. The server drops tools the user may not use, so
    /// the saved list is what it answers with.
    func updateAgentTools(id: AgentID, selection: AgentToolSelection) async throws -> AgentToolSelection {
        let operationID = try beginAgentMutation(id: id)
        defer { finishAgentMutation(id: id, operationID: operationID) }
        let value = try await runtime.restClient.send(LibreChatAgentToolsAPI.updateTools(
            agentID: id,
            tools: selection.resolvedTools,
            artifacts: selection.artifacts
        ))
        return LibreChatAgentTools.selection(fromAgent: value)
    }

    func saveAgentToolCredentials(pluginKey: String, values: [String: String]) async throws {
        _ = try activeAccountID()
        _ = try await runtime.restClient.send(
            LibreChatAgentToolsAPI.saveCredentials(pluginKey: pluginKey, values: values)
        )
    }

    func toolFavorites() async throws -> Set<ToolFavorite> {
        _ = try activeAccountID()
        return LibreChatAgentTools.toolFavorites(from: try await runtime.restClient.send(LibreChatAgentToolsAPI.toolFavorites()))
    }

    func setToolFavorite(_ favorite: ToolFavorite, isFavorite: Bool) async throws {
        _ = try activeAccountID()
        _ = try await runtime.restClient.send(LibreChatAgentToolsAPI.setToolFavorite(favorite, isFavorite: isFavorite))
    }
}


extension LibreChatRepository {
    func agentMCPTools() async throws -> [AgentMCPGroup] {
        let account = try activeAccountID()
        guard let role = activeUserRole, !role.isEmpty else { return [] }
        let permissions = try await runtime.restClient.send(LibreChatRolesAPI.get(roleName: role))
        guard permissions.mcpPermissions.use else { return [] }
        async let servers = runtime.restClient.send(LibreChatMCPAPI.servers())
        async let statuses = runtime.restClient.send(LibreChatMCPAPI.connectionStatuses())
        async let tools = runtime.restClient.send(LibreChatAgentToolsAPI.mcpTools())
        let (config, state, catalog) = try await (servers, statuses, tools)
        guard account == accountID, role == activeUserRole else { throw CancellationError() }
        return try AgentMCPGroup.groups(servers: config, statuses: state, catalog: catalog)
    }
}
