import Foundation
import LibreChatDomain
import LibreChatProtocol

extension LibreChatRepository {
    /// What the account's role allows with skills; nothing when it cannot be read.
    func skillPermissions() async throws -> SkillPermissions {
        _ = try activeAccountID()
        guard let role = activeUserRole?.trimmingCharacters(in: .whitespacesAndNewlines), !role.isEmpty else {
            return SkillPermissions()
        }
        return try await runtime.restClient.send(LibreChatRolesAPI.get(roleName: role)).skillPermissions
    }

    func skillLibraryPage(search: String, cursor: String?) async throws -> LibreChatSkillPageDTO {
        _ = try activeAccountID()
        return try await runtime.restClient.send(
            LibreChatSkillsAPI.list(search: search, limit: 50, cursor: cursor)
        )
    }

    func skill(id: SkillID) async throws -> LibreChatSkillDTO {
        _ = try activeAccountID()
        return try await runtime.restClient.send(LibreChatSkillAuthoringAPI.skill(id: id))
    }

    func createSkill(_ draft: SkillDraft) async throws -> LibreChatSkillDTO {
        _ = try activeAccountID()
        return try await runtime.restClient.send(LibreChatSkillAuthoringAPI.create(draft))
    }

    func updateSkill(_ skill: LibreChatSkillDTO, with draft: SkillDraft) async throws -> LibreChatSkillDTO {
        _ = try activeAccountID()
        return try await runtime.restClient.send(LibreChatSkillAuthoringAPI.update(
            id: SkillID(rawValue: skill.id),
            expectedVersion: skill.version,
            payload: draft.payload(updating: skill)
        ))
    }

    func deleteSkill(id: SkillID) async throws {
        _ = try activeAccountID()
        _ = try await runtime.restClient.send(LibreChatSkillAuthoringAPI.delete(id: id))
    }
}
