import Foundation
import LibreChatDomain
import LibreChatProtocol

extension LibreChatRepository {
    func memories() async throws -> MemorySnapshot {
        _ = try activeAccountID()
        let snapshot = try await runtime.restClient.send(
            LibreChatMemoriesAPI.list()
        ).domainModel()
        memoryCharacterLimit = snapshot.characterLimit
        return snapshot
    }

    func createMemory(_ input: CreateMemoryInput) async throws -> UserMemory {
        _ = try activeAccountID()
        let limit = try await resolvedMemoryCharacterLimit()
        let memory = try await runtime.restClient.send(
            LibreChatMemoriesAPI.create(input, characterLimit: limit)
        ).createdMemory()
        guard memory.key == input.key.trimmingCharacters(in: .whitespacesAndNewlines),
              memory.agentID == input.agentID else {
            throw LibreChatProtocolError.invalidResponse
        }
        return memory
    }

    func updateMemory(_ input: UpdateMemoryInput) async throws -> UserMemory {
        _ = try activeAccountID()
        let limit = try await resolvedMemoryCharacterLimit()
        let memory = try await runtime.restClient.send(
            LibreChatMemoriesAPI.update(input, characterLimit: limit)
        ).updatedMemory()
        guard memory.key == input.key.trimmingCharacters(in: .whitespacesAndNewlines),
              memory.agentID == input.agentID else {
            throw LibreChatProtocolError.invalidResponse
        }
        return memory
    }

    func deleteMemory(_ input: DeleteMemoryInput) async throws {
        _ = try activeAccountID()
        let response = try await runtime.restClient.send(
            LibreChatMemoriesAPI.delete(input)
        )
        guard response.deleted == true else { throw LibreChatProtocolError.invalidResponse }
    }

    func setMemoriesEnabled(_ enabled: Bool) async throws -> Bool {
        _ = try activeAccountID()
        return try await runtime.restClient.send(
            LibreChatMemoriesAPI.setEnabled(enabled)
        ).enabledValue()
    }
}
