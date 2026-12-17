import Foundation
import LibreChatDomain
import LibreChatProtocol

extension LibreChatRepository {
    func presets() async throws -> PresetLibrarySnapshot {
        let requestedProfileID = profile.id
        let requestedAccountID = try activeAccountID()
        let dtos = try await runtime.restClient.send(LibreChatPresetsAPI.list())
        guard profile.id == requestedProfileID,
              accountID == requestedAccountID else {
            throw LibreChatProtocolError.unsupported(
                "The active LibreChat account changed while presets were being loaded."
            )
        }
        return PresetLibraryMapper().snapshot(
            profileID: requestedProfileID,
            accountID: requestedAccountID,
            dtos: dtos
        )
    }

    func createPreset(
        _ request: PresetCreationRequest
    ) async throws -> PresetCreationOutcome {
        let operationID = try beginPresetMutation()
        defer { finishPresetMutation(operationID) }

        let requestedProfileID = profile.id
        let requestedAccountID = try activeAccountID()
        guard request.profileID == requestedProfileID,
              request.accountID == requestedAccountID else {
            throw PresetCreationError.reviewedScopeMismatch
        }

        // This network-backed catalog is the authorization/routing evidence
        // for the mutation. The UI's reviewed option is never sufficient on
        // its own, even when it came from this same repository moments ago.
        let catalog = try await targetCatalog(recentOptionID: nil)
        guard profile.id == requestedProfileID,
              accountID == requestedAccountID else {
            throw PresetCreationError.reviewedScopeMismatch
        }
        if let values = request.parameters, !values.isEmpty {
            let target = try request.validatedTarget(in: catalog)
            let policy = try await parameterPolicy(for: target)
            guard accountID == requestedAccountID, profile.id == requestedProfileID else {
                throw PresetCreationError.reviewedScopeMismatch
            }
            guard policy.filtered(values) == values else {
                throw LibreChatProtocolError.unsupported("Model settings changed. Review parameters before saving.")
            }
        }
        let createRequest = try LibreChatPresetsAPI.create(
            request,
            validatingAgainst: catalog
        )

        do {
            let dto = try await runtime.restClient.send(createRequest)
            guard profile.id == requestedProfileID,
                  accountID == requestedAccountID else {
                return .outcomeUnknown(.responseLostAfterDispatch)
            }
            do {
                return try LibreChatPresetsAPI.confirmedCreation(
                    from: dto,
                    for: request,
                    validatingAgainst: catalog
                )
            } catch {
                // A malformed 201 can follow a committed server upsert. The
                // owner directory is the only safe reconciliation surface.
            }
        } catch is CancellationError {
            // Cancellation may occur after the server committed the upsert.
        } catch let error as LibreChatProtocolError {
            guard Self.presetMutationIsUncertain(error) else { throw error }
        } catch let error as PresetCreationError {
            throw error
        } catch {
            // Decoding an already-received 2xx is also post-dispatch ambiguity.
        }

        return try await reconcilePresetCreation(
            request,
            profileID: requestedProfileID,
            accountID: requestedAccountID
        )
    }

    private func beginPresetMutation() throws -> UUID {
        guard presetMutationID == nil else {
            throw LibreChatProtocolError.unsupported("A preset is already being saved.")
        }
        let operationID = UUID()
        presetMutationID = operationID
        return operationID
    }

    private func finishPresetMutation(_ operationID: UUID) {
        guard presetMutationID == operationID else { return }
        presetMutationID = nil
    }

    private func reconcilePresetCreation(
        _ request: PresetCreationRequest,
        profileID requestedProfileID: ServerProfileID,
        accountID requestedAccountID: AccountID
    ) async throws -> PresetCreationOutcome {
        do {
            let dtos = try await runtime.restClient.send(LibreChatPresetsAPI.list())
            guard profile.id == requestedProfileID,
                  accountID == requestedAccountID else {
                return .outcomeUnknown(.reconciliationUnavailable)
            }
            let matches = dtos.filter { dto in
                (try? dto.domainModel().id) == request.presetID
            }
            guard matches.count == 1, let match = matches.first else {
                return .outcomeUnknown(.responseLostAfterDispatch)
            }

            // The owner row proves only that the non-idempotent create was
            // committed. Its model or agent may have been revoked after the
            // preflight and before this reconciliation read, so confirmation
            // must use new authenticated routing evidence rather than the
            // catalog captured before dispatch.
            let catalog = try await targetCatalog(recentOptionID: nil)
            guard profile.id == requestedProfileID,
                  accountID == requestedAccountID,
                  catalog.profileID == requestedProfileID,
                  catalog.accountID == requestedAccountID else {
                return .outcomeUnknown(.reconciliationUnavailable)
            }
            do {
                return try LibreChatPresetsAPI.confirmedCreation(
                    from: match,
                    for: request,
                    validatingAgainst: catalog
                )
            } catch {
                return .outcomeUnknown(.responseLostAfterDispatch)
            }
        } catch LibreChatProtocolError.unauthorized {
            throw LibreChatProtocolError.unauthorized
        } catch {
            return .outcomeUnknown(.reconciliationUnavailable)
        }
    }

    private static func presetMutationIsUncertain(
        _ error: LibreChatProtocolError
    ) -> Bool {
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
