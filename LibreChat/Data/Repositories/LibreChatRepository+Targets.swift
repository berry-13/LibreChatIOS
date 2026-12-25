import Foundation
import LibreChatDomain
import LibreChatProtocol
import OSLog

extension LibreChatRepository {
    func availableChatTargets() async throws -> [ChatTargetOption] {
        let catalog = try await targetCatalog(recentOptionID: nil)
        guard !catalog.options.isEmpty else {
            throw LibreChatProtocolError.unsupported(
                "This account has no selectable models or model specifications."
            )
        }
        return catalog.options
    }

    func newChatTargetCatalog() async throws -> TargetCatalogSnapshot {
        let requestedProfileID = profile.id
        let requestedAccountID = try activeAccountID()
        let recentOptionID: String?
        do {
            recentOptionID = try await cache.recentChatTargetOptionID(
                profileID: requestedProfileID,
                accountID: requestedAccountID
            )
        } catch {
            AppLog.persistence.error("Recent chat target preference could not be read.")
            recentOptionID = nil
        }
        guard profile.id == requestedProfileID, accountID == requestedAccountID else {
            throw LibreChatProtocolError.unsupported(
                "The active LibreChat account changed while models were being loaded."
            )
        }
        let catalog = try await targetCatalog(recentOptionID: recentOptionID)
        guard catalog.profileID == requestedProfileID,
              catalog.accountID == requestedAccountID,
              profile.id == requestedProfileID,
              accountID == requestedAccountID else {
            throw LibreChatProtocolError.unsupported(
                "The active LibreChat account changed while models were being loaded."
            )
        }
        return catalog
    }

    func recentChatTargetOptionIDs(
        profileID requestedProfileID: ServerProfileID,
        accountID requestedAccountID: AccountID
    ) async -> [String] {
        guard profile.id == requestedProfileID, accountID == requestedAccountID else { return [] }
        return (try? await cache.recentChatTargetOptionIDs(
            profileID: requestedProfileID,
            accountID: requestedAccountID
        )) ?? []
    }

    func rememberRecentChatTargetOptionID(
        _ optionID: String,
        profileID requestedProfileID: ServerProfileID,
        accountID requestedAccountID: AccountID
    ) async {
        do {
            guard profile.id == requestedProfileID,
                  accountID == requestedAccountID else {
                return
            }
            try await cache.saveRecentChatTargetOptionID(
                optionID,
                profileID: requestedProfileID,
                accountID: requestedAccountID
            )
        } catch {
            // The local draft already exists. A non-authoritative preference
            // write must never turn successful chat creation into a failure.
            AppLog.persistence.error("Recent chat target preference could not be saved.")
        }
    }

    func targetCatalog(recentOptionID: String?) async throws -> TargetCatalogSnapshot {
        let accountID = try activeAccountID()
        let endpointsRequest = APIRequest<JSONValue>(
            path: "api/endpoints",
            retryPolicy: .idempotent(maximumAttempts: 2)
        )
        let modelsRequest = APIRequest<JSONValue>(
            path: "api/models",
            retryPolicy: .idempotent(maximumAttempts: 2)
        )
        let startupRequest = APIRequest<StartupConfigDTO>(
            path: "api/config",
            retryPolicy: .idempotent(maximumAttempts: 2)
        )

        async let endpoints = runtime.restClient.send(endpointsRequest)
        async let models = runtime.restClient.send(modelsRequest)
        async let authenticatedStartup = runtime.restClient.send(startupRequest)
        let (endpointValue, modelValue, refreshedStartup) = try await (
            endpoints,
            models,
            authenticatedStartup
        )
        startupConfiguration = refreshedStartup

        let endpointObjects = endpointValue.objectValue ?? [:]
        let fetchedAt = Date()
        let credentialFlags = [
            "userProvide",
            "userProvideAccessKeyId",
            "userProvideSecretAccessKey",
            "userProvideSessionToken",
            "userProvideBearerToken"
        ]
        let userProvidedCredentialSlots: [String: String] = Dictionary(
            uniqueKeysWithValues: endpointObjects.compactMap { endpoint, value -> (String, String)? in
                let config = value.objectValue
                guard credentialFlags.contains(where: { config?[$0]?.boolValue == true }) else {
                    return nil
                }
                let keyName = config?["azure"]?.boolValue == true ? "azureOpenAI" : endpoint
                return (endpoint, keyName)
            }
        )
        async let agentDiscovery = savedAgentDiscovery(
            endpointConfigured: endpointObjects["agents"]?.objectValue != nil
        )
        async let credentialSlotEvidence = userKeyEvidence(
            endpoints: Set(userProvidedCredentialSlots.values),
            fetchedAt: fetchedAt
        )
        let (resolvedAgentDiscovery, resolvedSlotEvidence) = try await (
            agentDiscovery,
            credentialSlotEvidence
        )
        let credentialEvidence: [String: TargetCredentialEvidence] = Dictionary(
            uniqueKeysWithValues: userProvidedCredentialSlots.map {
                ($0.key, resolvedSlotEvidence[$0.value] ?? .unavailable)
            }
        )

        return TargetCatalogMapper().snapshot(
            profileID: profile.id,
            accountID: accountID,
            fetchedAt: fetchedAt,
            baseURL: profile.baseURL,
            endpoints: endpointValue,
            models: modelValue,
            startup: refreshedStartup,
            agentDiscovery: resolvedAgentDiscovery,
            credentialEvidence: credentialEvidence,
            recentOptionID: recentOptionID
        )
    }

    private func savedAgentDiscovery(endpointConfigured: Bool) async throws -> AgentTargetDiscovery {
        guard endpointConfigured else { return .notSupported }
        var cursor: String?
        var seenCursors = Set<String>()
        var options: [ChatTargetOption] = []
        var seenAgentIDs = Set<String>()

        for _ in 0..<20 {
            var query = [
                URLQueryItem(name: "requiredPermission", value: "1"),
                URLQueryItem(name: "limit", value: "1000")
            ]
            if let cursor { query.append(URLQueryItem(name: "cursor", value: cursor)) }

            let request = APIRequest<AgentListResponseDTO>(
                path: "api/agents",
                queryItems: query,
                retryPolicy: .idempotent(maximumAttempts: 2)
            )
            let page: AgentListResponseDTO
            do {
                page = try await runtime.restClient.send(request)
            } catch LibreChatProtocolError.unauthorized {
                throw LibreChatProtocolError.unauthorized
            } catch let LibreChatProtocolError.httpStatus(status, _, _) where status == 403 {
                return .permissionDenied
            } catch let LibreChatProtocolError.httpStatus(status, _, _) where status == 404 || status == 405 {
                return .unavailable
            } catch {
                AppLog.compatibility.error("Saved-agent discovery unavailable; agent targets are disabled.")
                return .unavailable
            }

            for dto in page.data {
                guard let option = try? dto.targetOption(baseURL: profile.baseURL),
                      let agentID = option.target.agentID,
                      seenAgentIDs.insert(agentID).inserted else { continue }
                options.append(option)
                if options.count >= 5_000 { return .available(options) }
            }

            guard page.hasMore else { return .available(options) }
            guard let next = page.after?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !next.isEmpty,
                  seenCursors.insert(next).inserted else {
                throw LibreChatProtocolError.invalidResponse
            }
            cursor = next
        }
        throw LibreChatProtocolError.invalidResponse
    }
}
