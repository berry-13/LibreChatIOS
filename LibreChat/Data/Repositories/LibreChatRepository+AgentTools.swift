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
        return await agentCapabilities(endpoints: endpoints)
    }

    private func agentCapabilities(endpoints: JSONValue) async -> [AgentCapability] {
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
    func updateAgentTools(id: AgentID, selection: AgentToolSelection,
                          collaboration: [String: JSONValue] = [:]) async throws -> AgentToolSelection {
        let operationID = try beginAgentMutation(id: id)
        defer { finishAgentMutation(id: id, operationID: operationID) }
        let value = try await runtime.restClient.send(LibreChatAgentToolsAPI.updateTools(
            agentID: id,
            tools: selection.resolvedTools,
            artifacts: selection.artifacts, collaboration: collaboration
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

struct AgentFileSnapshot: Sendable {
    let list: AgentFileList
    let profile: ServerProfileID
    let account: AccountID
    let baseURL: URL
}

extension LibreChatRepository {
    // A transfer can be interrupted when the scene resigns active. The
    // editor itself stays valid for subsequent transfers on the same account.
    private func validateFiles(_ snapshot: AgentFileSnapshot, epoch: UInt64) throws {
        try Task.checkCancellation()
        guard snapshot.account == accountID, snapshot.profile == profile.id,
              snapshot.baseURL == profile.baseURL, epoch == fileTransferEpoch else {
            throw AgentManagementError.unavailable
        }
    }

    func agentFiles(_ id: AgentID) async throws -> AgentFileSnapshot {
        let account = try activeAccountID()
        let server = profile.id
        let baseURL = profile.baseURL
        let epoch = fileTransferEpoch
        let client = runtime.restClient
        async let agent = client.send(LibreChatAgentToolsAPI.agent(id: id))
        async let records = client.send(AgentFileList.request(id))
        async let policy = client.send(APIRequest<FileConfigurationDTO>(path: "api/files/config"))
        let endpoints = try await client.send(LibreChatAgentToolsAPI.endpoints())
        let capabilities = await agentCapabilities(endpoints: endpoints)
        let list = try await AgentFileList(agentID: id, agent: agent, records: records,
                                           capabilities: capabilities, endpoints: endpoints, policy: policy)
        let snapshot = AgentFileSnapshot(list: list, profile: server, account: account, baseURL: baseURL)
        try validateFiles(snapshot, epoch: epoch)
        return snapshot
    }

    func addAgentFile(_ document: ImportedDocument, to snapshot: AgentFileSnapshot,
                      purpose: AgentFilePurpose) async throws -> String {
        let epoch = fileTransferEpoch
        try validateFiles(snapshot, epoch: epoch)
        guard snapshot.list.enabled.contains(purpose), !document.data.isEmpty else {
            throw LibreChatProtocolError.unsupported("Check the file and the agent’s upload permissions.")
        }
        let id = snapshot.list.agentID
        let operation = try beginAgentMutation(id: id)
        defer { finishAgentMutation(id: id, operationID: operation) }
        let fileID = UUID().uuidString.lowercased()
        let boundary = "LibreChat-\(UUID().uuidString)"
        let file = FileManager.default.temporaryDirectory.appending(path: "agent-\(fileID)")
        let body = file.appendingPathExtension("body")
        defer {
            try? FileManager.default.removeItem(at: file)
            try? FileManager.default.removeItem(at: body)
        }
        try document.data.write(to: file)
        try LibreChatProjectUpload.writeBody(
            from: file, filename: document.name, mimeType: document.mime ?? "application/octet-stream",
            fileID: fileID, boundary: boundary, to: body, agent: (id, purpose)
        )
        try validateFiles(snapshot, epoch: epoch)
        let uploaded = try await runtime.restClient.sendUploadFile(
            LibreChatProjectUpload.request(boundary: boundary), bodyFileURL: body, progress: { _ in }
        )
        try validateFiles(snapshot, epoch: epoch)
        guard let uploadedID = uploaded.fileID else { throw LibreChatProtocolError.invalidResponse }
        return uploadedID
    }

    func removeAgentFile(_ file: LibreChatFileDTO, from snapshot: AgentFileSnapshot,
                         purpose: AgentFilePurpose) async throws {
        let epoch = fileTransferEpoch
        try validateFiles(snapshot, epoch: epoch)
        let id = snapshot.list.agentID
        let operation = try beginAgentMutation(id: id)
        defer { finishAgentMutation(id: id, operationID: operation) }
        _ = try await runtime.restClient.send(snapshot.list.remove(file, from: purpose))
        try validateFiles(snapshot, epoch: epoch)
    }
}
