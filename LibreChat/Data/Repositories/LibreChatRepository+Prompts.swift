import Foundation
import LibreChatDomain
import LibreChatProtocol

extension LibreChatRepository {
    func promptGroups(_ query: PromptTemplateQuery) async throws -> PromptTemplatePage {
        _ = try activeAccountID()
        return try await runtime.restClient.send(
            LibreChatPromptsAPI.groups(query)
        ).domainModel()
    }

    /// The server's shared category directory (same endpoint the web
    /// client's prompt CategorySelector reads), backing the category
    /// dropdown in prompt and agent editors.
    func promptCategories() async throws -> [String] {
        _ = try activeAccountID()
        return try await runtime.restClient.send(
            LibreChatPromptsAPI.categories()
        )
        .map(\.value)
        .filter { !$0.isEmpty }
    }

    func recordPromptUsage(groupID: PromptGroupID) async throws -> Int {
        _ = try activeAccountID()
        return try await runtime.restClient.send(
            LibreChatPromptsAPI.recordUsage(groupID: groupID)
        ).count()
    }

    func promptManagementDetail(groupID: PromptGroupID) async throws -> PromptManagementDetail {
        let requestedProfileID = profile.id
        let requestedAccountID = try activeAccountID()
        let groupDTO = try await runtime.restClient.send(
            LibreChatPromptsAPI.group(groupID: groupID)
        )
        let versionDTOs = try await runtime.restClient.send(
            LibreChatPromptsAPI.versions(groupID: groupID)
        )
        guard profile.id == requestedProfileID, accountID == requestedAccountID else {
            throw PromptManagementError.unavailable
        }
        let group = try groupDTO.managedDomainModel()
        guard group.id == groupID else { throw PromptManagementError.invalidResponse }
        var seen = Set<PromptVersionID>()
        let versions = try versionDTOs.map { dto -> ManagedPromptVersion in
            let version = try dto.domainModel(expectedGroupID: groupID)
            guard seen.insert(version.id).inserted else {
                throw PromptManagementError.invalidResponse
            }
            return version
        }
        guard versions.contains(where: { $0.id == group.productionVersionID }) else {
            throw PromptManagementError.invalidResponse
        }
        return PromptManagementDetail(group: group, versions: versions)
    }

    func createPromptGroup(_ input: CreatePromptGroupInput) async throws -> PromptManagementDetail {
        let operationID = try beginPromptMutation()
        defer { finishPromptMutation(operationID) }
        let requestedProfileID = profile.id
        let requestedAccountID = try activeAccountID()
        do {
            let response = try await runtime.restClient.send(LibreChatPromptsAPI.create(input))
            guard profile.id == requestedProfileID, accountID == requestedAccountID else {
                throw PromptManagementError.outcomeUnknown
            }
            guard let groupDTO = response.group,
                  let versionDTO = response.prompt else {
                throw PromptManagementError.outcomeUnknown
            }
            let group = try groupDTO.managedDomainModel()
            let version = try versionDTO.domainModel(expectedGroupID: group.id)
            guard group.productionVersionID == version.id else {
                throw PromptManagementError.outcomeUnknown
            }
            // A valid-but-foreign echo must not confirm a one-shot create:
            // the returned record has to match what was submitted.
            func normalized(_ value: String) -> String {
                value.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            let submittedCommand = normalized(input.command ?? "")
            guard normalized(group.name) == normalized(input.name),
                  normalized(group.summary) == normalized(input.summary),
                  normalized(group.command ?? "") == submittedCommand,
                  normalized(version.text) == normalized(input.text),
                  version.kind == input.kind else {
                throw PromptManagementError.outcomeUnknown
            }
            return PromptManagementDetail(group: group, versions: [version])
        } catch is CancellationError {
            throw PromptManagementError.outcomeUnknown
        } catch let error as PromptManagementError {
            throw error
        } catch let error as LibreChatProtocolError {
            if Self.promptMutationIsUncertain(error) {
                throw PromptManagementError.outcomeUnknown
            }
            throw error
        } catch {
            throw PromptManagementError.outcomeUnknown
        }
    }

    func addPromptVersion(_ input: AddPromptVersionInput) async throws -> ManagedPromptVersion {
        let operationID = try beginPromptMutation()
        defer { finishPromptMutation(operationID) }
        let requestedProfileID = profile.id
        let requestedAccountID = try activeAccountID()
        do {
            let response = try await runtime.restClient.send(LibreChatPromptsAPI.addVersion(input))
            guard profile.id == requestedProfileID, accountID == requestedAccountID else {
                throw PromptManagementError.outcomeUnknown
            }
            guard let prompt = response.prompt else {
                throw PromptManagementError.outcomeUnknown
            }
            let version = try prompt.domainModel(expectedGroupID: input.groupID)
            // A same-group stale version must not confirm the one-shot add:
            // require an exact echo of the authored text and kind.
            func normalized(_ value: String?) -> String {
                (value ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            }
            guard normalized(version.text) == normalized(input.text),
                  version.kind == input.kind else {
                throw PromptManagementError.outcomeUnknown
            }
            return version
        } catch is CancellationError {
            throw PromptManagementError.outcomeUnknown
        } catch let error as PromptManagementError {
            throw error
        } catch let error as LibreChatProtocolError {
            if Self.promptMutationIsUncertain(error) {
                throw PromptManagementError.outcomeUnknown
            }
            throw error
        } catch {
            throw PromptManagementError.outcomeUnknown
        }
    }

    func updatePromptGroup(_ input: UpdatePromptGroupInput) async throws -> ManagedPromptGroup {
        let operationID = try beginPromptMutation()
        defer { finishPromptMutation(operationID) }
        let requestedProfileID = profile.id
        let requestedAccountID = try activeAccountID()
        do {
            _ = try await runtime.restClient.send(LibreChatPromptsAPI.updateGroup(input))
        } catch is CancellationError {
            // The request may already have been applied. Reconcile below.
        } catch let error as PromptManagementError {
            throw error
        } catch let error as LibreChatProtocolError {
            guard Self.promptMutationIsUncertain(error) else { throw error }
        }
        do {
            let dto = try await runtime.restClient.send(
                LibreChatPromptsAPI.group(groupID: input.groupID)
            )
            guard profile.id == requestedProfileID, accountID == requestedAccountID else {
                throw PromptManagementError.outcomeUnknown
            }
            let group = try dto.managedDomainModel()
            guard Self.matches(group, input: input) else {
                throw PromptManagementError.outcomeUnknown
            }
            return group
        } catch LibreChatProtocolError.unauthorized {
            throw LibreChatProtocolError.unauthorized
        } catch let error as PromptManagementError {
            throw error
        } catch {
            throw PromptManagementError.outcomeUnknown
        }
    }

    func promotePromptVersion(
        groupID: PromptGroupID,
        versionID: PromptVersionID
    ) async throws -> ManagedPromptGroup {
        let operationID = try beginPromptMutation()
        defer { finishPromptMutation(operationID) }
        let requestedProfileID = profile.id
        let requestedAccountID = try activeAccountID()
        let preflight = try await promptManagementDetail(groupID: groupID)
        guard preflight.versions.contains(where: { $0.id == versionID }) else {
            throw PromptManagementError.invalidInput(
                "The selected version does not belong to this template."
            )
        }
        do {
            _ = try await runtime.restClient.send(
                LibreChatPromptsAPI.promote(versionID: versionID)
            )
        } catch is CancellationError {
            // Reconcile exact production identity below.
        } catch let error as PromptManagementError {
            throw error
        } catch let error as LibreChatProtocolError {
            guard Self.promptMutationIsUncertain(error) else { throw error }
        }
        do {
            let dto = try await runtime.restClient.send(
                LibreChatPromptsAPI.group(groupID: groupID)
            )
            guard profile.id == requestedProfileID, accountID == requestedAccountID else {
                throw PromptManagementError.outcomeUnknown
            }
            let group = try dto.managedDomainModel()
            guard group.id == groupID, group.productionVersionID == versionID else {
                throw PromptManagementError.outcomeUnknown
            }
            return group
        } catch LibreChatProtocolError.unauthorized {
            throw LibreChatProtocolError.unauthorized
        } catch let error as PromptManagementError {
            throw error
        } catch {
            throw PromptManagementError.outcomeUnknown
        }
    }

    private func beginPromptMutation() throws -> UUID {
        guard promptMutationID == nil else {
            throw PromptManagementError.unavailable
        }
        let operationID = UUID()
        promptMutationID = operationID
        return operationID
    }

    private func finishPromptMutation(_ operationID: UUID) {
        guard promptMutationID == operationID else { return }
        promptMutationID = nil
    }

    private static func promptMutationIsUncertain(_ error: LibreChatProtocolError) -> Bool {
        switch error {
        case .transport, .decoding, .invalidResponse, .serverNotReady:
            true
        case let .httpStatus(status, _, _) where status >= 500:
            true
        default:
            false
        }
    }
}

extension LibreChatRepository {
    func promptRevisions(for group: PromptTemplateGroup) async throws -> [PromptRevision] {
        let account = try activeAccountID()
        let server = profile.id
        let result = try await runtime.restClient.send(LibreChatPromptsAPI.revisions(groupID: group.id))
        guard accountID == account, profile.id == server else { throw PromptManagementError.unavailable }
        return try result.choices(for: group)
    }

    func promptText(for group: PromptTemplateGroup, revision: PromptRevision?) async throws -> String {
        let account = try activeAccountID()
        let server = profile.id
        let text: String
        if let revision, revision.source != group.source { throw PromptManagementError.invalidResponse }
        if let revision, revision.source == .native {
            // The resolve endpoint only accepts numbered versions for Langfuse.
            guard let id = revision.promptId else { throw PromptManagementError.invalidResponse }
            var match = try await runtime.restClient.send(LibreChatPromptsAPI.version(id: id))
            guard match.id == id else { throw PromptManagementError.invalidResponse }
            // Exact reads return the stored fields. Match the production resolver for legacy records.
            if match.type == nil { match.type = PromptTemplateKind.text.rawValue }
            text = try match.domainModel(expectedGroupID: group.id).text
        } else {
            let response = try await runtime.restClient.send(
                LibreChatPromptsAPI.resolve(groupID: group.id, version: revision?.version)
            )
            text = try response.text(for: group, version: revision?.version)
        }
        guard accountID == account, profile.id == server else { throw PromptManagementError.unavailable }
        return text
    }
}

struct LangfuseContext: Equatable, Sendable {
    let profile: ServerProfileID
    let account: AccountID
    let access: LangfuseAccess
    let epoch: UInt64
}

extension LibreChatRepository {
    func langfuseContext() -> LangfuseContext? {
        guard let accountID, let access = LangfuseAccess(startupConfiguration) else { return nil }
        return LangfuseContext(profile: profile.id, account: accountID, access: access, epoch: fileTransferEpoch)
    }

    func langfuse<Response>(_ request: APIRequest<Response>, in context: LangfuseContext) async throws -> Response {
        guard context == langfuseContext() else { throw PromptManagementError.unavailable }
        try Task.checkCancellation()
        let operation: UUID? = request.method == .get ? nil : try beginPromptMutation()
        defer { if let operation { finishPromptMutation(operation) } }
        let response = try await runtime.restClient.send(request)
        guard context == langfuseContext() else { throw PromptManagementError.unavailable }
        try Task.checkCancellation()
        return response
    }
}
