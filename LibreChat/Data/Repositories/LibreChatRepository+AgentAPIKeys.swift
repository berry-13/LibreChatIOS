import Foundation
import LibreChatDomain
import LibreChatProtocol

extension LibreChatRepository {
    func agentAPIKeys() async throws -> [AgentAPIKey] {
        try await runtime.restClient.send(LibreChatAgentAPIKeysAPI.list()).domainModel()
    }

    func createAgentAPIKey(_ draft: AgentAPIKeyDraft) async throws -> CreatedAgentAPIKey {
        try await runtime.restClient.send(LibreChatAgentAPIKeysAPI.create(draft)).createdKey()
    }

    func deleteAgentAPIKey(id: String) async throws {
        _ = try await runtime.restClient.send(LibreChatAgentAPIKeysAPI.delete(id: id))
    }
}
