import Foundation
import LibreChatDomain
import LibreChatProtocol

extension LibreChatRepository {
    func skillInvocationCatalog(
        for target: ConversationTarget
    ) async throws -> SkillInvocationCatalog {
        let requestedProfileID = profile.id
        let requestedAccountID = try activeAccountID()
        guard let roleName = activeUserRole?.trimmingCharacters(in: .whitespacesAndNewlines),
              !roleName.isEmpty,
              GenerationEndpointPolicy.route(for: target).supportsResumableV2 else {
            throw SkillInvocationError.unavailable
        }
        let roleRequest = try LibreChatRolesAPI.get(roleName: roleName)

        async let endpointsValue = runtime.restClient.send(APIRequest<JSONValue>(
            path: "api/endpoints",
            retryPolicy: .idempotent(maximumAttempts: 2)
        ))
        async let startupValue = runtime.restClient.send(APIRequest<StartupConfigDTO>(
            path: "api/config",
            retryPolicy: .idempotent(maximumAttempts: 2)
        ))
        async let roleValue = runtime.restClient.send(roleRequest)
        async let activeStateValue = runtime.restClient.send(
            LibreChatSkillsAPI.activeStates()
        )
        async let firstPageValue = runtime.restClient.send(
            LibreChatSkillsAPI.list(limit: 100)
        )

        let (endpoints, startup, role, activeStates, firstPage) = try await (
            endpointsValue,
            startupValue,
            roleValue,
            activeStateValue,
            firstPageValue
        )
        guard profile.id == requestedProfileID,
              accountID == requestedAccountID,
              role.skillPermissions.use,
              endpoints.objectValue?["agents"]?.objectValue?["capabilities"]?.arrayValue?
                .contains(where: { $0.stringValue == "skills" }) == true else {
            throw SkillInvocationError.unavailable
        }

        var wireSkills = firstPage.skills
        var page = firstPage
        var seenIDs = Set(firstPage.skills.compactMap(\.id))
        guard seenIDs.count == firstPage.skills.compactMap(\.id).count else {
            throw SkillInvocationError.invalidCatalog
        }
        var pageCount = 1
        while page.hasMore == true, pageCount < 10 {
            guard let cursor = page.after?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !cursor.isEmpty else {
                throw SkillInvocationError.invalidCatalog
            }
            page = try await runtime.restClient.send(
                LibreChatSkillsAPI.list(limit: 100, cursor: cursor)
            )
            for skill in page.skills {
                guard let id = skill.id, seenIDs.insert(id).inserted else {
                    throw SkillInvocationError.invalidCatalog
                }
                wireSkills.append(skill)
            }
            pageCount += 1
        }
        guard page.hasMore != true else { throw SkillInvocationError.invalidCatalog }

        let scope: SkillInvocationTargetScope
        if target.endpoint == "agents" {
            guard let rawAgentID = target.agentID?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !rawAgentID.isEmpty else { throw SkillInvocationError.unavailable }
            let detail = try await agent(id: AgentID(rawValue: rawAgentID))
            scope = SkillInvocationTargetScope(
                capabilityEnabled: true,
                savedAgentScope: detail.skillScope
            )
        } else {
            guard let configuration = target.ephemeralAgent else {
                throw SkillInvocationError.unavailable
            }
            scope = SkillInvocationTargetScope(
                capabilityEnabled: true,
                ephemeralScope: configuration.skillScope,
                ephemeralBadgeEnabled: configuration.skillScope == nil
            )
        }

        guard profile.id == requestedProfileID,
              accountID == requestedAccountID else {
            throw SkillInvocationError.targetChanged
        }
        let sharedDefaultActive = startup.interface?
            .objectValue?["skills"]?
            .objectValue?["defaultActiveOnShare"]?
            .boolValue == true
        return try LibreChatSkillsMapper.catalog(
            profileID: requestedProfileID,
            accountID: requestedAccountID,
            target: target,
            page: LibreChatSkillPageDTO(
                skills: wireSkills,
                hasMore: false,
                after: nil
            ),
            activeStates: activeStates,
            scope: scope,
            sharedDefaultActive: sharedDefaultActive
        )
    }

    func accountSkillCatalog() async throws -> AccountSkillCatalog {
        let requestedProfileID = profile.id
        let requestedAccountID = try activeAccountID()
        guard let roleName = activeUserRole?.trimmingCharacters(in: .whitespacesAndNewlines),
              !roleName.isEmpty else {
            throw SkillManagementError.unavailable
        }
        let roleRequest = try LibreChatRolesAPI.get(roleName: roleName)

        async let endpointsValue = runtime.restClient.send(APIRequest<JSONValue>(
            path: "api/endpoints",
            retryPolicy: .idempotent(maximumAttempts: 2)
        ))
        async let startupValue = runtime.restClient.send(APIRequest<StartupConfigDTO>(
            path: "api/config",
            retryPolicy: .idempotent(maximumAttempts: 2)
        ))
        async let roleValue = runtime.restClient.send(roleRequest)
        async let activeStateValue = runtime.restClient.send(
            LibreChatSkillsAPI.activeStates()
        )
        async let firstPageValue = runtime.restClient.send(
            LibreChatSkillsAPI.list(limit: 100)
        )

        let (endpoints, startup, role, activeStates, firstPage) = try await (
            endpointsValue,
            startupValue,
            roleValue,
            activeStateValue,
            firstPageValue
        )
        guard profile.id == requestedProfileID,
              accountID == requestedAccountID,
              role.skillPermissions.use,
              endpoints.objectValue?["agents"]?.objectValue?["capabilities"]?.arrayValue?
                .contains(where: { $0.stringValue == "skills" }) == true else {
            throw SkillManagementError.unavailable
        }

        var wireSkills = firstPage.skills
        var page = firstPage
        var seenIDs = Set(firstPage.skills.compactMap(\.id))
        guard seenIDs.count == firstPage.skills.compactMap(\.id).count else {
            throw SkillManagementError.invalidCatalog
        }
        var seenCursors = Set<String>()
        var pageCount = 1
        while page.hasMore == true {
            guard pageCount < 100, wireSkills.count <= 10_000,
                  let cursor = page.after?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !cursor.isEmpty,
                  seenCursors.insert(cursor).inserted else {
                throw SkillManagementError.invalidCatalog
            }
            page = try await runtime.restClient.send(
                LibreChatSkillsAPI.list(limit: 100, cursor: cursor)
            )
            for skill in page.skills {
                guard let id = skill.id, seenIDs.insert(id).inserted else {
                    throw SkillManagementError.invalidCatalog
                }
                wireSkills.append(skill)
            }
            pageCount += 1
        }
        guard wireSkills.count <= 10_000,
              profile.id == requestedProfileID,
              accountID == requestedAccountID else {
            throw SkillManagementError.reviewedScopeMismatch
        }

        let sharedDefaultActive = startup.interface?
            .objectValue?["skills"]?
            .objectValue?["defaultActiveOnShare"]?
            .boolValue == true
        return try LibreChatSkillsMapper.accountCatalog(
            profileID: requestedProfileID,
            accountID: requestedAccountID,
            page: LibreChatSkillPageDTO(skills: wireSkills, hasMore: false, after: nil),
            activeStates: activeStates,
            sharedDefaultActive: sharedDefaultActive
        )
    }

    func pinnedOrder() async throws -> [String] {
        try await runtime.restClient.send(LibreChatPinnedOrderAPI.get())
    }

    func replacePinnedOrder(_ keys: [String]) async throws -> [String] {
        try await runtime.restClient.send(try LibreChatPinnedOrderAPI.update(keys))
    }

    func chatFavorites() async throws -> [ChatFavorite] {
        let response = try await runtime.restClient.send(LibreChatFavoritesAPI.list())
        return response.compactMap(\.favorite)
    }

    /// Whole-list replacement through LibreChat's one-shot favorites POST.
    /// The decoded response is authoritative; a lost response is reconciled
    /// by the next read, never by reposting.
    func replaceChatFavorites(_ favorites: [ChatFavorite]) async throws -> [ChatFavorite] {
        let response = try await runtime.restClient.send(
            try LibreChatFavoritesAPI.replace(favorites)
        )
        return response.compactMap(\.favorite)
    }

    func setSkillActivation(
        _ request: SkillActivationRequest
    ) async throws -> SkillActivationOutcome {
        guard skillActivationMutationID == nil else {
            throw SkillManagementError.mutationInProgress
        }
        let operationID = UUID()
        skillActivationMutationID = operationID
        defer {
            if skillActivationMutationID == operationID {
                skillActivationMutationID = nil
            }
        }

        let requestedProfileID = profile.id
        let requestedAccountID = try activeAccountID()
        guard request.profileID == requestedProfileID,
              request.accountID == requestedAccountID else {
            throw SkillManagementError.reviewedScopeMismatch
        }
        guard LibreChatSkillsAPI.isMutableSkillID(request.skillID.rawValue) else {
            throw SkillManagementError.immutableSkillIdentifier
        }

        let before = try await accountSkillCatalog()
        guard profile.id == requestedProfileID,
              accountID == requestedAccountID,
              before.profileID == requestedProfileID,
              before.accountID == requestedAccountID,
              before.isComplete else {
            throw SkillManagementError.reviewedScopeMismatch
        }
        guard let skill = before.skill(id: request.skillID),
              skill.canChangeActivation else {
            throw SkillManagementError.skillUnavailable
        }
        guard skill.isActive != request.isActive else {
            return .confirmed(before)
        }

        var nextStates = Dictionary(
            uniqueKeysWithValues: before.explicitStates.map { ($0.key.rawValue, $0.value) }
        )
        nextStates[request.skillID.rawValue] = request.isActive
        let update = try LibreChatSkillsAPI.updateActiveStates(nextStates)

        do {
            let response = try await runtime.restClient.send(update)
            guard profile.id == requestedProfileID,
                  accountID == requestedAccountID else {
                return .outcomeUnknown(.responseLostAfterDispatch)
            }
            if response.states[request.skillID.rawValue] == request.isActive,
               response.states.keys.allSatisfy(LibreChatSkillsAPI.isMutableSkillID) {
                return .confirmed(Self.applyingSkillActivation(
                    response.states,
                    requested: request,
                    to: before
                ))
            }
            return try await reconcileSkillActivation(request)
        } catch LibreChatProtocolError.unauthorized {
            throw LibreChatProtocolError.unauthorized
        } catch let error as LibreChatProtocolError {
            guard Self.skillActivationMutationIsUncertain(error) else { throw error }
            return try await reconcileSkillActivation(request)
        } catch is CancellationError {
            return try await reconcileSkillActivation(request)
        } catch {
            return try await reconcileSkillActivation(request)
        }
    }

    private func reconcileSkillActivation(
        _ request: SkillActivationRequest
    ) async throws -> SkillActivationOutcome {
        do {
            let catalog = try await accountSkillCatalog()
            guard catalog.profileID == request.profileID,
                  catalog.accountID == request.accountID,
                  profile.id == request.profileID,
                  accountID == request.accountID else {
                return .outcomeUnknown(.reconciliationUnavailable)
            }
            guard let skill = catalog.skill(id: request.skillID),
                  catalog.explicitStates[request.skillID] == request.isActive,
                  skill.isActive == request.isActive else {
                return .notConfirmed(catalog)
            }
            return .confirmed(catalog)
        } catch LibreChatProtocolError.unauthorized {
            throw LibreChatProtocolError.unauthorized
        } catch {
            return .outcomeUnknown(.reconciliationUnavailable)
        }
    }

    private static func applyingSkillActivation(
        _ states: [String: Bool],
        requested request: SkillActivationRequest,
        to catalog: AccountSkillCatalog
    ) -> AccountSkillCatalog {
        var skills = catalog.skills
        if let index = skills.firstIndex(where: { $0.id == request.skillID }) {
            skills[index].isActive = request.isActive
            skills[index].activationBasis = .explicitOverride
        }
        return AccountSkillCatalog(
            profileID: catalog.profileID,
            accountID: catalog.accountID,
            skills: skills,
            explicitStates: Dictionary(uniqueKeysWithValues: states.map {
                (SkillID(rawValue: $0.key), $0.value)
            }),
            fetchedAt: Date(),
            isComplete: catalog.isComplete
        )
    }

    private static func skillActivationMutationIsUncertain(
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
