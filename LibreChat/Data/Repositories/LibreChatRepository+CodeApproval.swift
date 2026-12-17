import Foundation
import LibreChatDomain
import LibreChatProtocol

/// What the composer's code controls read for one chat: the deployment's
/// code sessions, the agents the chat can reach, and the inputs of the web's
/// workspace derivation apart from the chat's own decision and the machines'
/// live status.
struct CodeComposerContext: Sendable {
    var config: CodeSessionsConfig
    var reachable: ReachableCodeAgents
    var preferredApprovalMode: CodeApprovalMode?
    var workspace: CodeWorkspaceInputs
}

extension LibreChatRepository {
    /// The web's `useCodeApprovalMode` and `useCodeWorkspace` inputs: the
    /// deployment's policy, the agents the chat can reach and the machines
    /// they run on. Nil outside the agents endpoint.
    func codeComposerContext(for conversation: LibreChatDomain.Conversation, addedAgentID: String?) async -> CodeComposerContext? {
        guard let account = try? activeAccountID(),
              addedAgentID != nil || conversation.target?.endpoint == "agents" || conversation.target?.endpointType == "agents",
              let endpoints = try? await runtime.restClient.send(LibreChatAgentToolsAPI.endpoints()),
              let config = LibreChatCodeApprovalAPI.config(endpoints: endpoints) else { return nil }
        let capabilities = LibreChatCodeApprovalAPI.capabilities(endpoints: endpoints)
        let rootID = conversation.target?.agentID?.nonEmptyValue
        var lookup: [String: CodeRoutingAgent] = [:]
        var queue = [rootID, addedAgentID].compactMap { $0 }
        var asked = Set<String>()
        // Linked agents are fetched breadth first; a graph past the cap stays
        // incomplete, which withholds Full access and asks for no workspace
        // the server would not use, as an agent the web could not find does.
        while let id = queue.first, asked.count < Self.codeApprovalAgentLimit {
            queue.removeFirst()
            guard asked.insert(id).inserted, !Task.isCancelled else { continue }
            guard let agent = LibreChatCodeApprovalAPI.routingAgent(
                try? await runtime.restClient.send(LibreChatCodeApprovalAPI.agent(id: id))
            ) else { continue }
            lookup[agent.id] = agent
            queue += LibreChatCodeApprovalAPI.linkedAgentIds(agent).filter { !asked.contains($0) }
        }
        let root = rootID.flatMap { lookup[$0] }
        let added = addedAgentID.flatMap { lookup[$0] }
        let reachable = CodeApprovalRules.reachableAgents(
            roots: addedAgentID == nil ? [root] : [root, added],
            expectedRootIds: addedAgentID == nil ? [rootID] : [rootID, addedAgentID],
            lookup: lookup,
            capabilities: capabilities
        )
        var startup = startupConfiguration
        if startup == nil {
            startup = try? await runtime.restClient.send(APIRequest<StartupConfigDTO>(
                path: "api/config",
                retryPolicy: .idempotent(maximumAttempts: 2)
            ))
        }
        // An unreadable role runs no code, as the web's `useHasAccess` reads it.
        var canRunCode = false
        if let roleName = activeUserRole?.trimmingCharacters(in: .whitespacesAndNewlines), !roleName.isEmpty,
           let role = try? await runtime.restClient.send(APIRequest<JSONValue>(path: "api/roles/\(roleName)", pathComponents: ["api", "roles", roleName])) {
            canRunCode = role.objectValue?["permissions"]?.objectValue?["RUN_CODE"]?.objectValue?["USE"]?.boolValue == true
        }
        let isDraft = conversation.id.isLocalDraft
        return CodeComposerContext(
            config: config,
            reachable: reachable,
            preferredApprovalMode: preferredCodeApprovalMode(),
            workspace: CodeWorkspaceInputs(
                conversationId: isDraft ? nil : conversation.id.rawValue,
                isAgentsConversation: true,
                agentId: rootID,
                addedAgentId: addedAgentID,
                primaryAgent: root,
                addedAgent: added,
                agents: lookup,
                config: config,
                protocolSupport: LibreChatCodeWorkspaceAPI.protocolSupport(from: startup),
                canRunCode: canRunCode,
                capabilities: capabilities,
                preferredWorkspaces: codeWorkspacePreferences(account)
            )
        )
    }

    /// Remembers a picked workspace for the chat's root agents on its
    /// machine. A hint for the next chat, never a grant or a binding.
    func rememberCodeWorkspace(_ selection: CodeWorkspaceSelection, agentIds: [String]) {
        guard let account = try? activeAccountID(), !agentIds.isEmpty else { return }
        let key = Self.codeWorkspacePreferenceKey(account)
        var saved = (UserDefaults.standard.array(forKey: key) as? [[String]]) ?? []
        let keys = agentIds.map { CodeWorkspaceRules.preferenceKey(environmentId: selection.environmentId, agentId: $0) }
        saved.removeAll { $0.count == 2 && keys.contains($0[0]) }
        // A bounded recently-used list, as the web keeps; evictions only bring the chooser back.
        saved = Array((keys.map { [$0, selection.workspaceId] } + saved).prefix(100))
        UserDefaults.standard.set(saved, forKey: key)
    }

    /// An explicit move, attach or detach of a saved chat's sealed decision.
    func replaceCodeDecision(conversationID: ConversationID, from: [CodeWorkspaceSelection], to: [CodeWorkspaceSelection]) async throws -> LibreChatCodeWorkspaceAPI.DecisionResponse {
        _ = try activeAccountID()
        let decided = try await runtime.restClient.send(
            LibreChatCodeWorkspaceAPI.replaceDecision(conversationID: conversationID.rawValue, from: from, to: to)
        )
        guard decided.conversationId == conversationID.rawValue else { throw LibreChatProtocolError.invalidResponse }
        return decided
    }

    private func codeWorkspacePreferences(_ account: AccountID) -> [String: String] {
        let saved = (UserDefaults.standard.array(forKey: Self.codeWorkspacePreferenceKey(account)) as? [[String]]) ?? []
        var preferences: [String: String] = [:]
        for entry in saved where entry.count == 2 && preferences[entry[0]] == nil {
            preferences[entry[0]] = entry[1]
        }
        return preferences
    }

    private static func codeWorkspacePreferenceKey(_ account: AccountID) -> String {
        "codeWorkspacePreferences.\(account.rawValue)"
    }

    func setCodeApprovalMode(_ mode: CodeApprovalMode, conversationID: ConversationID) async throws {
        _ = try activeAccountID()
        _ = try await runtime.restClient.send(LibreChatCodeApprovalAPI.setMode(conversationID: conversationID.rawValue, mode: mode))
    }

    /// The reader's last pick on this device, so a new chat opens the way they
    /// left the last one. A hint, never a grant: it passes the same policy gate.
    func preferredCodeApprovalMode() -> CodeApprovalMode? {
        guard let account = try? activeAccountID() else { return nil }
        return UserDefaults.standard.string(forKey: Self.codeApprovalPreferenceKey(account)).flatMap(CodeApprovalMode.init(rawValue:))
    }

    func rememberCodeApprovalMode(_ mode: CodeApprovalMode) {
        guard let account = try? activeAccountID() else { return }
        UserDefaults.standard.set(mode.rawValue, forKey: Self.codeApprovalPreferenceKey(account))
    }

    private static let codeApprovalAgentLimit = 24

    private static func codeApprovalPreferenceKey(_ account: AccountID) -> String {
        "codeApprovalMode.\(account.rawValue)"
    }
}

private extension String {
    var nonEmptyValue: String? { isEmpty ? nil : self }
}
