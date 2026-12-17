import Foundation
import LibreChatDomain
import LibreChatProtocol

extension LibreChatRepository {
    func agentAPIKeys() async throws -> (keys: [AgentAPIKey], grants: Bool) {
        let response = try await keyRequest(LibreChatAgentAPIKeysAPI.list())
        return (response.domainModel(), response.grants == true)
    }

    private func keyRequest<Response>(_ request: APIRequest<Response>) async throws -> Response {
        let account = try activeAccountID()
        let server = profile.id
        let result = try await runtime.restClient.send(request)
        guard accountID == account, profile.id == server else { throw CancellationError() }
        return result
    }

    func keyGrantAgents() async throws -> [KeyGrantAgent] {
        try await keyRequest(LibreChatAgentAPIKeysAPI.grantAgents()).agents
    }

    func keyGrant(keyID: String, agentID: String) async throws -> KeyMCPGrant {
        try await keyRequest(LibreChatAgentAPIKeysAPI.grant(keyID: keyID, agentID: agentID))
    }

    func confirmKeyGrant(keyID: String, agentID: String, draft: KeyGrantDraft) async throws -> KeyMCPGrant {
        try await keyRequest(LibreChatAgentAPIKeysAPI.confirmGrant(keyID: keyID, agentID: agentID, draft: draft))
    }

    func revokeKeyGrant(keyID: String, agentID: String, grant: KeyMCPGrant) async throws {
        _ = try await keyRequest(LibreChatAgentAPIKeysAPI.revokeGrant(keyID: keyID, agentID: agentID, grant: grant))
    }

    func createAgentAPIKey(_ draft: AgentAPIKeyDraft) async throws -> CreatedAgentAPIKey {
        try await runtime.restClient.send(LibreChatAgentAPIKeysAPI.create(draft)).createdKey()
    }

    func deleteAgentAPIKey(id: String) async throws {
        _ = try await runtime.restClient.send(LibreChatAgentAPIKeysAPI.delete(id: id))
    }
}
