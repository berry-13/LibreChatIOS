import Foundation
import LibreChatDomain
import LibreChatProtocol

extension LibreChatRepository {
    /// The composer's approval mode for a chat, as the web's
    /// `useCodeApprovalMode` derives it: the deployment's policy, the agents
    /// the chat can reach and the machines they run on.
    func codeApprovalState(for conversation: LibreChatDomain.Conversation) async -> CodeApprovalState {
        guard (try? activeAccountID()) != nil,
              conversation.target?.endpoint == "agents" || conversation.target?.endpointType == "agents",
              let endpoints = try? await runtime.restClient.send(LibreChatAgentToolsAPI.endpoints()),
              let config = LibreChatCodeApprovalAPI.config(endpoints: endpoints),
              config.approvalsEnabled == true else { return CodeApprovalState() }
        let rootID = conversation.target?.agentID?.nonEmptyValue
        var lookup: [String: CodeRoutingAgent] = [:]
        var queue = rootID.map { [$0] } ?? []
        var asked = Set<String>()
        // Linked agents are fetched breadth first; a graph past the cap stays incomplete, which
        // only withholds Full access, as an agent the web could not find does.
        while let id = queue.first, asked.count < Self.codeApprovalAgentLimit {
            queue.removeFirst()
            guard asked.insert(id).inserted, !Task.isCancelled else { continue }
            guard let agent = LibreChatCodeApprovalAPI.routingAgent(
                try? await runtime.restClient.send(LibreChatCodeApprovalAPI.agent(id: id))
            ) else { continue }
            lookup[agent.id] = agent
            queue += LibreChatCodeApprovalAPI.linkedAgentIds(agent).filter { !asked.contains($0) }
        }
        let reachable = CodeApprovalRules.reachableAgents(
            roots: [rootID.flatMap { lookup[$0] }],
            expectedRootIds: [rootID],
            lookup: lookup,
            capabilities: LibreChatCodeApprovalAPI.capabilities(endpoints: endpoints)
        )
        return CodeApprovalRules.state(
            isAgentsEndpoint: true,
            decision: conversation.code,
            config: config,
            reachable: reachable,
            preferred: preferredCodeApprovalMode()
        )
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
