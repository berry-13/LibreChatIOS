import Foundation
import LibreChatDomain
import LibreChatProtocol
import OSLog

extension LibreChatRepository {
    func agents(
        search: String? = nil,
        cursor: String? = nil,
        limit: Int = 25
    ) async throws -> ChatAgentPage {
        try await agentPage(LibreChatAgentsAPI.list(search: search, cursor: cursor, limit: limit))
    }

    func agents(
        search: String?,
        cursor: String?,
        limit: Int,
        filter: AgentDirectoryFilter
    ) async throws -> ChatAgentPage {
        try await agentPage(LibreChatAgentsAPI.list(search: search, cursor: cursor, limit: limit, filter: filter))
    }

    func agentCategories() async throws -> [AgentCategory] {
        _ = try activeAccountID()
        let response = try await runtime.restClient.send(LibreChatAgentMarketplaceAPI.categories())
        return LibreChatAgentMarketplaceAPI.categories(from: response)
    }

    private func agentPage(_ request: APIRequest<AgentListResponseDTO>) async throws -> ChatAgentPage {
        _ = try activeAccountID()
        let response = try await runtime.restClient.send(request)
        let nextCursor: String?
        if response.hasMore {
            guard let value = response.after?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !value.isEmpty else {
                throw LibreChatProtocolError.invalidResponse
            }
            nextCursor = value
        } else {
            nextCursor = nil
        }

        var seen = Set<AgentID>()
        let agents = response.data.compactMap { dto -> ChatAgentSummary? in
            guard let agent = try? dto.summaryModel(avatarBaseURL: profile.baseURL),
                  seen.insert(agent.id).inserted else {
                return nil
            }
            return agent
        }
        return ChatAgentPage(agents: agents, nextCursor: nextCursor)
    }

    func agent(id: AgentID) async throws -> ChatAgentDetail {
        _ = try activeAccountID()
        let request = try LibreChatAgentsAPI.detail(id: id)
        let detail = try await runtime.restClient.send(request).domainModel()
        guard detail.id == id else { throw LibreChatProtocolError.invalidResponse }
        return detail
    }

    func createBasicAgent(
        _ request: BasicAgentCreationRequest
    ) async throws -> BasicAgentCreationOutcome {
        let operationID = try beginBasicAgentCreation()
        defer { finishBasicAgentCreation(operationID) }

        let requestedProfileID = profile.id
        let requestedAccountID = try activeAccountID()
        guard request.profileID == requestedProfileID,
              request.accountID == requestedAccountID else {
            throw BasicAgentCreationError.reviewedScopeMismatch
        }
        guard let capabilities = profile.capabilities,
              capabilities.authenticatedPolicyVerified == true,
              capabilities.supportsAgents,
              capabilities.agentPermissions?.canManageMetadata == true else {
            throw LibreChatProtocolError.unsupported(
                "This account is not authorized to create saved agents."
            )
        }

        // The displayed model is only review context. Fetch the small raw
        // provider/model catalog again for this exact account immediately
        // before building the one-shot mutation.
        let modelDTO = try await runtime.restClient.send(
            LibreChatAgentsAPI.modelsForBasicCreation()
        )
        guard profile.id == requestedProfileID,
              accountID == requestedAccountID else {
            throw BasicAgentCreationError.reviewedScopeMismatch
        }
        let catalog = modelDTO.basicAgentCreationCatalog(
            profileID: requestedProfileID,
            accountID: requestedAccountID
        )
        let createRequest = try LibreChatAgentsAPI.createBasic(
            request,
            validatingAgainst: catalog
        )

        do {
            let response = try await runtime.restClient.rawResponse(
                method: createRequest.method,
                path: createRequest.path,
                pathComponents: createRequest.pathComponents,
                queryItems: createRequest.queryItems,
                headers: createRequest.headers,
                body: createRequest.body,
                authorized: createRequest.authorization == .bearer,
                retryPolicy: createRequest.retryPolicy
            )
            guard profile.id == requestedProfileID,
                  accountID == requestedAccountID else {
                return .outcomeUnknown(.responseLostAfterDispatch)
            }
            do {
                let dto = try JSONDecoder().decode(
                    LibreChatBasicAgentCreationResponseDTO.self,
                    from: response.data
                )
                let outcome = try LibreChatAgentsAPI.confirmedBasicCreation(
                    from: dto,
                    statusCode: response.statusCode,
                    for: request,
                    validatingAgainst: catalog
                )
                // The 201 echo carries only identity fields; an owner
                // expanded read verifies the authored metadata before the
                // sheet reports success. (The VIEW-filtered surface hides
                // instructions, so those remain POST-allowlist-trusted.)
                switch outcome {
                case .confirmed(let result):
                    func normalized(_ value: String?) -> String {
                        (value ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                    }
                    let detail = try await runtime.restClient.send(
                        LibreChatAgentsAPI.expanded(id: result.agentID)
                    ).domainModel()
                    guard detail.id == result.agentID,
                          normalized(detail.name) == normalized(request.name),
                          normalized(detail.description) == normalized(request.description),
                          detail.provider == request.reviewedModel.provider,
                          detail.model == request.reviewedModel.model else {
                        return .outcomeUnknown(.responseLostAfterDispatch)
                    }
                    return .confirmed(result)
                case .outcomeUnknown:
                    break
                }
            } catch {
                AppLog.generation.error("Agent creation verification read failed: \(String(describing: error), privacy: .public)")
                // A malformed 2xx or wrong success status may still follow a
                // committed create. Never repeat the POST, the outcome stays
                // unknown and reconciliation owns it.
                return .outcomeUnknown(.responseLostAfterDispatch)
            }
        } catch is CancellationError {
            // Cancellation may race a committed server mutation.
        } catch let error as LibreChatProtocolError {
            guard Self.basicAgentCreationIsUncertain(error) else { throw error }
        } catch let error as BasicAgentCreationError {
            throw error
        } catch {
            // A response that cannot be decoded is post-dispatch ambiguity.
        }

        return try await reconcileBasicAgentCreation(
            request,
            profileID: requestedProfileID,
            accountID: requestedAccountID
        )
    }

    func agentManagementDetail(id: AgentID) async throws -> ManagedAgentMetadata {
        let requestedProfileID = profile.id
        let requestedAccountID = try activeAccountID()
        let detail = try await runtime.restClient.send(
            LibreChatAgentsAPI.expanded(id: id)
        ).managedDomainModel()
        guard profile.id == requestedProfileID,
              accountID == requestedAccountID else {
            throw AgentManagementError.unavailable
        }
        guard detail.id == id else { throw AgentManagementError.invalidResponse }
        return detail
    }

    func agentResourcePermissions(id: AgentID) async throws -> AgentResourcePermissions {
        let requestedProfileID = profile.id
        let requestedAccountID = try activeAccountID()
        let detail = try await agent(id: id)
        guard let resourceID = detail.resourceID else {
            throw AgentManagementError.invalidResponse
        }
        let permissions = try await runtime.restClient.send(
            LibreChatAgentsAPI.effectivePermissions(resourceID: resourceID)
        ).domainModel()
        guard profile.id == requestedProfileID,
              accountID == requestedAccountID else {
            throw AgentManagementError.unavailable
        }
        return permissions
    }

    func agentVersions(id: AgentID) async throws -> AgentVersionHistory {
        let requestedProfileID = profile.id
        let requestedAccountID = try activeAccountID()
        let history = try await runtime.restClient.send(
            LibreChatAgentsAPI.versions(id: id)
        ).domainModel(agentID: id)
        guard profile.id == requestedProfileID,
              accountID == requestedAccountID,
              history.agentID == id else {
            throw AgentManagementError.unavailable
        }
        return history
    }

    func updateAgentMetadata(
        _ input: AgentMetadataUpdateInput
    ) async throws -> ManagedAgentMetadata {
        let expected = try LibreChatAgentsAPI.metadataBody(input)
        let operationID = try beginAgentMutation(id: input.agentID)
        defer { finishAgentMutation(id: input.agentID, operationID: operationID) }
        let requestedProfileID = profile.id
        let requestedAccountID = try activeAccountID()

        _ = try await agentManagementDetail(id: input.agentID)

        do {
            let response = try await runtime.restClient.send(
                LibreChatAgentsAPI.updateMetadata(input)
            ).managedDomainModel()
            guard profile.id == requestedProfileID,
                  accountID == requestedAccountID else {
                throw AgentManagementError.outcomeUnknown
            }
            if Self.matches(response, expected: expected, id: input.agentID) {
                return response
            }
            // A malformed or mismatched 2xx response is ambiguous because the
            // server may already have committed the PATCH. Reconcile below.
        } catch is CancellationError {
            // URLSession cancellation may occur after the mutation reached the
            // server. Reconcile below without issuing another PATCH.
        } catch let error as AgentManagementError {
            throw error
        } catch let error as LibreChatProtocolError {
            guard Self.agentMutationIsUncertain(error) else { throw error }
        } catch {
            // Decoding a 2xx response can fail after the mutation committed.
        }

        return try await reconcileAgentMetadata(
            id: input.agentID,
            expected: expected,
            profileID: requestedProfileID,
            accountID: requestedAccountID
        )
    }

    func duplicateAgent(id: AgentID) async throws -> ChatAgentSummary {
        let operationID = try beginAgentMutation(id: id)
        defer { finishAgentMutation(id: id, operationID: operationID) }
        let requestedProfileID = profile.id
        let requestedAccountID = try activeAccountID()

        _ = try await agentManagementDetail(id: id)

        do {
            let response = try await runtime.restClient.send(
                LibreChatAgentsAPI.duplicate(id: id)
            )
            guard profile.id == requestedProfileID,
                  accountID == requestedAccountID,
                  let agentDTO = response.agent else {
                throw AgentManagementError.outcomeUnknown
            }
            // The duplicate handler attempts to grant owner ACL after create,
            // but still returns 201 if that grant fails. Only a subsequent
            // directory read may prove EDIT, so the immediate acknowledgement
            // must remain fail-closed.
            let copy = try agentDTO.summaryModel(canEdit: false)
            guard copy.id != id else { throw AgentManagementError.outcomeUnknown }
            return copy
        } catch is CancellationError {
            throw AgentManagementError.outcomeUnknown
        } catch let error as AgentManagementError {
            throw error
        } catch let error as LibreChatProtocolError {
            if Self.agentMutationIsUncertain(error) {
                throw AgentManagementError.outcomeUnknown
            }
            throw error
        } catch {
            throw AgentManagementError.outcomeUnknown
        }
    }

    func revertAgentVersion(
        _ version: AgentVersionSummary
    ) async throws -> ManagedAgentMetadata {
        guard version.isRestorable, version.coordinate.serverIndex >= 0 else {
            throw AgentManagementError.invalidInput(
                "This saved agent version is no longer available. Refresh the history."
            )
        }
        let id = version.coordinate.agentID
        let operationID = try beginAgentMutation(id: id)
        defer { finishAgentMutation(id: id, operationID: operationID) }
        let requestedProfileID = profile.id
        let requestedAccountID = try activeAccountID()

        // Fetch the live array immediately before dispatch. The raw server
        // index is mutation authority, so a compacted, stale, or fabricated
        // summary must never select a different hidden configuration.
        let history = try await agentVersions(id: id)
        guard let liveVersion = history.versions.first(where: {
            $0.coordinate.serverIndex == version.coordinate.serverIndex
        }), liveVersion == version else {
            throw AgentManagementError.invalidInput(
                "This saved agent version changed. Refresh the history before restoring it."
            )
        }
        guard profile.id == requestedProfileID,
              accountID == requestedAccountID else {
            throw AgentManagementError.unavailable
        }

        do {
            let response = try await runtime.restClient.send(
                LibreChatAgentsAPI.revert(version.coordinate)
            ).managedDomainModel()
            guard profile.id == requestedProfileID,
                  accountID == requestedAccountID,
                  response.id == id else {
                throw AgentManagementError.outcomeUnknown
            }
            return response
        } catch is CancellationError {
            throw AgentManagementError.outcomeUnknown
        } catch let error as AgentManagementError {
            throw error
        } catch let error as LibreChatProtocolError {
            if Self.agentMutationIsUncertain(error) {
                throw AgentManagementError.outcomeUnknown
            }
            throw error
        } catch {
            // A 2xx can arrive after the server committed the full hidden
            // configuration but before its safe acknowledgement decodes.
            throw AgentManagementError.outcomeUnknown
        }
    }

    func deleteAgent(id: AgentID) async throws {
        let operationID = try beginAgentMutation(id: id)
        defer { finishAgentMutation(id: id, operationID: operationID) }
        let requestedProfileID = profile.id
        let requestedAccountID = try activeAccountID()
        let permissions = try await agentResourcePermissions(id: id)
        guard permissions.canDelete else {
            throw AgentManagementError.insufficientPermission
        }

        do {
            let response = try await runtime.restClient.send(
                LibreChatAgentsAPI.delete(id: id)
            )
            guard profile.id == requestedProfileID,
                  accountID == requestedAccountID else {
                throw AgentManagementError.outcomeUnknown
            }
            if response.confirmsDeletion() { return }
            // A malformed 2xx may still follow a committed deletion.
        } catch is CancellationError {
            // Cancellation after dispatch is ambiguous; reconcile below.
        } catch let error as AgentManagementError {
            throw error
        } catch let error as LibreChatProtocolError {
            if case let .httpStatus(status, _, _) = error, status == 404 {
                return
            }
            guard Self.agentMutationIsUncertain(error) else { throw error }
        } catch {
            // A decoding failure after a 2xx is also ambiguous.
        }

        try await reconcileAgentDeletion(
            id: id,
            profileID: requestedProfileID,
            accountID: requestedAccountID
        )
    }

    private func beginBasicAgentCreation() throws -> UUID {
        guard basicAgentCreationID == nil else {
            throw LibreChatProtocolError.unsupported("An agent is already being created.")
        }
        let operationID = UUID()
        basicAgentCreationID = operationID
        return operationID
    }

    private func finishBasicAgentCreation(_ operationID: UUID) {
        guard basicAgentCreationID == operationID else { return }
        basicAgentCreationID = nil
    }

    private func reconcileBasicAgentCreation(
        _ request: BasicAgentCreationRequest,
        profileID requestedProfileID: ServerProfileID,
        accountID requestedAccountID: AccountID
    ) async throws -> BasicAgentCreationOutcome {
        do {
            // LibreChat does not accept a caller-owned idempotency key for
            // agent creation. This bounded owner-directory read can reveal
            // the possible result to the next refresh, but even one exact new
            // row cannot be cryptographically attributed to this POST when
            // another client may create concurrently. Keep the outcome
            // unknown instead of inventing confirmation or reposting.
            _ = try await runtime.restClient.send(
                LibreChatAgentsAPI.list(search: request.name, limit: 100)
            )
            guard profile.id == requestedProfileID,
                  accountID == requestedAccountID else {
                return .outcomeUnknown(.reconciliationUnavailable)
            }
            return .outcomeUnknown(.responseLostAfterDispatch)
        } catch LibreChatProtocolError.unauthorized {
            throw LibreChatProtocolError.unauthorized
        } catch {
            return .outcomeUnknown(.reconciliationUnavailable)
        }
    }

    private static func basicAgentCreationIsUncertain(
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

    private func beginAgentMutation(id: AgentID) throws -> UUID {
        guard agentMutationIDs[id] == nil else {
            throw AgentManagementError.unavailable
        }
        let operationID = UUID()
        agentMutationIDs[id] = operationID
        return operationID
    }

    private func finishAgentMutation(id: AgentID, operationID: UUID) {
        guard agentMutationIDs[id] == operationID else { return }
        agentMutationIDs[id] = nil
    }

    private func reconcileAgentMetadata(
        id: AgentID,
        expected: LibreChatAgentMetadataUpdateDTO,
        profileID: ServerProfileID,
        accountID expectedAccountID: AccountID
    ) async throws -> ManagedAgentMetadata {
        do {
            let response = try await runtime.restClient.send(
                LibreChatAgentsAPI.expanded(id: id)
            ).managedDomainModel()
            guard profile.id == profileID,
                  accountID == expectedAccountID,
                  Self.matches(response, expected: expected, id: id) else {
                throw AgentManagementError.outcomeUnknown
            }
            return response
        } catch LibreChatProtocolError.unauthorized {
            throw LibreChatProtocolError.unauthorized
        } catch let error as AgentManagementError {
            throw error
        } catch {
            throw AgentManagementError.outcomeUnknown
        }
    }

    private func reconcileAgentDeletion(
        id: AgentID,
        profileID: ServerProfileID,
        accountID expectedAccountID: AccountID
    ) async throws {
        do {
            let response = try await runtime.restClient.send(
                LibreChatAgentsAPI.detail(id: id)
            ).domainModel()
            guard profile.id == profileID,
                  accountID == expectedAccountID else {
                throw AgentManagementError.outcomeUnknown
            }
            guard response.id == id else {
                throw AgentManagementError.outcomeUnknown
            }
            throw AgentManagementError.deletionNotApplied
        } catch LibreChatProtocolError.unauthorized {
            throw LibreChatProtocolError.unauthorized
        } catch let error as LibreChatProtocolError {
            if case let .httpStatus(status, _, _) = error, status == 404 {
                guard profile.id == profileID,
                      accountID == expectedAccountID else {
                    throw AgentManagementError.outcomeUnknown
                }
                return
            }
            throw AgentManagementError.outcomeUnknown
        } catch let error as AgentManagementError {
            throw error
        } catch {
            throw AgentManagementError.outcomeUnknown
        }
    }

    private static func agentMutationIsUncertain(_ error: LibreChatProtocolError) -> Bool {
        switch error {
        case .transport, .decoding, .invalidResponse, .serverNotReady:
            true
        case let .httpStatus(status, _, _) where status >= 500:
            true
        default:
            false
        }
    }

    static func matches(
        _ metadata: ManagedAgentMetadata,
        expected: LibreChatAgentMetadataUpdateDTO,
        id: AgentID
    ) -> Bool {
        metadata.id == id
            && metadata.name == expected.name
            && (metadata.description ?? "") == expected.description
            && (metadata.category ?? "") == expected.category
    }

    static func matches(
        _ group: ManagedPromptGroup,
        input: UpdatePromptGroupInput
    ) -> Bool {
        let name = input.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let summary = input.summary.trimmingCharacters(in: .whitespacesAndNewlines)
        let category = input.category.trimmingCharacters(in: .whitespacesAndNewlines)
        let command = input.command?.trimmingCharacters(in: .whitespacesAndNewlines)
        return group.id == input.groupID
            && group.name == name
            && group.summary == summary
            && group.category == category
            && group.command == (command?.isEmpty == false ? command : nil)
    }
}
