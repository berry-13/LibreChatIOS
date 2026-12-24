import Foundation
import UniformTypeIdentifiers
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

extension LibreChatRepository {
    func skillFiles(skillID: SkillID) async throws -> [LibreChatSkillFileDTO] {
        _ = try activeAccountID()
        return try await runtime.restClient.send(LibreChatSkillFilesAPI.files(skillID: skillID)).files
    }

    func skillFileContent(skillID: SkillID, relativePath: String) async throws -> LibreChatSkillFileContentDTO {
        _ = try activeAccountID()
        return try await runtime.restClient.send(
            LibreChatSkillFilesAPI.content(skillID: skillID, relativePath: relativePath)
        )
    }

    /// Replaces a text file's contents, refused if it changed since it was opened.
    /// Replaces the file only if `revision` is still current; returns the new revision.
    func saveSkillFile(
        skillID: SkillID,
        file: LibreChatSkillFileDTO,
        revision: String?,
        text: String
    ) async throws -> String? {
        _ = try activeAccountID()
        return try await runtime.restClient.send(LibreChatSkillFilesAPI.upload(
            skillID: skillID,
            relativePath: file.relativePath,
            data: Data(text.utf8),
            mimeType: file.mimeType ?? "text/plain",
            expectedFileID: revision ?? file.fileID
        )).fileID
    }

    func addSkillFile(skillID: SkillID, from url: URL) async throws {
        _ = try activeAccountID()
        let (data, mimeType) = try Self.readPickedFile(url)
        _ = try await runtime.restClient.send(LibreChatSkillFilesAPI.upload(
            skillID: skillID,
            relativePath: url.lastPathComponent,
            data: data,
            mimeType: mimeType
        ))
    }

    func deleteSkillFile(skillID: SkillID, relativePath: String) async throws {
        _ = try activeAccountID()
        _ = try await runtime.restClient.send(
            LibreChatSkillFilesAPI.delete(skillID: skillID, relativePath: relativePath)
        )
    }

    func importSkill(from url: URL) async throws {
        _ = try activeAccountID()
        let (data, _) = try Self.readPickedFile(url)
        _ = try await runtime.restClient.send(
            LibreChatSkillFilesAPI.importSkill(data: data, filename: url.lastPathComponent)
        )
    }

    func installSkillFromGitHub(
        source: String,
        selection: SkillRepositoryChoices.Selection?
    ) async throws -> SkillRepositoryChoices {
        _ = try activeAccountID()
        return try await runtime.restClient.send(
            LibreChatSkillFilesAPI.installFromGitHub(source: source, selection: selection)
        )
    }

    /// On unless the server's `interface.skills.githubImport` turns it off.
    func offersGitHubSkillInstall() async -> Bool {
        startupConfiguration?.interface?["skills"]?.objectValue?["githubImport"]?.boolValue != false
    }

    private static func readPickedFile(_ url: URL) throws -> (Data, String) {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        guard size <= LibreChatSkillFilesAPI.maximumFileBytes else {
            throw LibreChatProtocolError.unsupported("The file is too large.")
        }
        let data = try Data(contentsOf: url)
        let mimeType = UTType(filenameExtension: url.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
        return (data, mimeType)
    }
}
