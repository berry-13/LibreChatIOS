import Foundation
import LibreChatDomain
import LibreChatProtocol
import OSLog

extension LibreChatRepository {
    // MARK: - User-provided provider credentials

    func userKeyCatalog() async throws -> UserKeyCatalog {
        let requestedProfileID = profile.id
        let requestedAccountID = try activeAccountID()
        let endpointValue = try await runtime.restClient.send(
            APIRequest<JSONValue>(
                path: "api/endpoints",
                retryPolicy: .idempotent(maximumAttempts: 2)
            )
        )
        guard profile.id == requestedProfileID, accountID == requestedAccountID else {
            throw LibreChatProtocolError.unsupported(
                "The active LibreChat account changed while provider credentials were being loaded."
            )
        }

        let fetchedAt = Date()
        let discovered = UserKeyCatalogMapper().requirements(from: endpointValue)
        let evidence = try await userKeyAvailability(
            endpointIDs: Set(discovered.map(\.id)),
            fetchedAt: fetchedAt
        )
        guard profile.id == requestedProfileID, accountID == requestedAccountID else {
            throw LibreChatProtocolError.unsupported(
                "The active LibreChat account changed while provider credentials were being loaded."
            )
        }
        return UserKeyCatalog(
            profileID: requestedProfileID,
            accountID: requestedAccountID,
            fetchedAt: fetchedAt,
            requirements: discovered.map { requirement in
                var requirement = requirement
                requirement.availability = evidence[requirement.id] ?? .unavailable
                return requirement
            }
        )
    }

    func saveUserKey(_ input: UserKeyUpdateInput) async throws -> UserKeyMutationResult {
        let requestedProfileID = profile.id
        let requestedAccountID = try activeAccountID()
        let catalog = try await userKeyCatalog()
        guard catalog.profileID == requestedProfileID,
              catalog.accountID == requestedAccountID,
              profile.id == requestedProfileID,
              accountID == requestedAccountID,
              let requirement = catalog.requirements.first(where: { $0.id == input.endpointID }) else {
            throw UserKeyError.endpointUnavailable
        }
        let encodedValue = try UserKeyCredentialEncoder().encode(
            input.credentials,
            for: requirement
        )
        let request = try LibreChatUserKeysAPI.update(
            endpointID: input.endpointID,
            encodedValue: encodedValue,
            expiresAt: input.expiresAt
        )
        do {
            _ = try await runtime.restClient.send(request)
        } catch LibreChatProtocolError.unauthorized {
            throw LibreChatProtocolError.unauthorized
        } catch let error as LibreChatProtocolError {
            if Self.isAmbiguousUserKeyMutationFailure(error) {
                // Status can prove a first-time save or an exact expiry change,
                // but it can never prove that an existing secret was rotated.
                if let availability = try? await userKeyStatus(input.endpointID),
                   Self.statusProvesSave(
                    availability,
                    prior: requirement.availability,
                    requestedExpiry: input.expiresAt
                   ) {
                    return .confirmed(availability)
                }
                return .deliveryUncertain
            }
            throw error
        } catch is CancellationError {
            return .deliveryUncertain
        } catch {
            return .deliveryUncertain
        }

        guard profile.id == requestedProfileID, accountID == requestedAccountID else {
            return .deliveryUncertain
        }
        let availability = (try? await userKeyStatus(input.endpointID))
            ?? .stored(expiresAt: input.expiresAt)
        return availability.isUsable ? .confirmed(availability) : .deliveryUncertain
    }

    func revokeUserKey(_ endpointID: UserKeyEndpointID) async throws -> UserKeyMutationResult {
        let requestedProfileID = profile.id
        let requestedAccountID = try activeAccountID()
        let catalog = try await userKeyCatalog()
        guard catalog.profileID == requestedProfileID,
              catalog.accountID == requestedAccountID,
              catalog.requirements.contains(where: { $0.id == endpointID }),
              profile.id == requestedProfileID,
              accountID == requestedAccountID else {
            throw UserKeyError.endpointUnavailable
        }
        do {
            _ = try await runtime.restClient.send(
                LibreChatUserKeysAPI.revoke(endpointID: endpointID)
            )
        } catch LibreChatProtocolError.unauthorized {
            throw LibreChatProtocolError.unauthorized
        } catch let error as LibreChatProtocolError {
            guard Self.isAmbiguousUserKeyMutationFailure(error) else { throw error }
            if try await userKeyStatus(endpointID) == .missing {
                return .confirmed(.missing)
            }
            return .deliveryUncertain
        } catch is CancellationError {
            if try await userKeyStatus(endpointID) == .missing {
                return .confirmed(.missing)
            }
            return .deliveryUncertain
        } catch {
            return .deliveryUncertain
        }
        guard profile.id == requestedProfileID, accountID == requestedAccountID else {
            return .deliveryUncertain
        }
        let availability = try await userKeyStatus(endpointID)
        return availability == .missing ? .confirmed(.missing) : .deliveryUncertain
    }

    private func userKeyStatus(_ endpointID: UserKeyEndpointID) async throws -> UserKeyAvailability {
        try await runtime.restClient.send(
            LibreChatUserKeysAPI.status(endpointID: endpointID)
        ).domainAvailability(at: Date())
    }

    private func userKeyAvailability(
        endpointIDs: Set<UserKeyEndpointID>,
        fetchedAt: Date
    ) async throws -> [UserKeyEndpointID: UserKeyAvailability] {
        let restClient = runtime.restClient
        return try await withThrowingTaskGroup(
            of: (UserKeyEndpointID, UserKeyAvailability).self,
            returning: [UserKeyEndpointID: UserKeyAvailability].self
        ) { group in
            for endpointID in endpointIDs {
                group.addTask {
                    do {
                        let value = try await restClient.send(
                            LibreChatUserKeysAPI.status(endpointID: endpointID)
                        )
                        return (endpointID, value.domainAvailability(at: fetchedAt))
                    } catch LibreChatProtocolError.unauthorized {
                        throw LibreChatProtocolError.unauthorized
                    } catch {
                        return (endpointID, .unavailable)
                    }
                }
            }
            var result: [UserKeyEndpointID: UserKeyAvailability] = [:]
            for try await (endpointID, availability) in group {
                result[endpointID] = availability
            }
            return result
        }
    }

    private static func isAmbiguousUserKeyMutationFailure(
        _ error: LibreChatProtocolError
    ) -> Bool {
        switch error {
        case .transport, .invalidResponse, .decoding, .serverNotReady:
            true
        case let .httpStatus(status, _, _):
            status >= 500
        default:
            false
        }
    }

    private static func statusProvesSave(
        _ availability: UserKeyAvailability,
        prior: UserKeyAvailability,
        requestedExpiry: Date?
    ) -> Bool {
        guard case let .stored(actualExpiry) = availability else { return false }
        if case .missing = prior { return true }
        switch (requestedExpiry, actualExpiry) {
        case (nil, nil):
            return false
        case let (requested?, actual?):
            return abs(requested.timeIntervalSince(actual)) < 2
                && prior != availability
        default:
            return false
        }
    }

    func userKeyEvidence(
        endpoints: Set<String>,
        fetchedAt: Date
    ) async throws -> [String: TargetCredentialEvidence] {
        guard !endpoints.isEmpty else { return [:] }
        let restClient = runtime.restClient
        return try await withThrowingTaskGroup(
            of: (String, TargetCredentialEvidence).self,
            returning: [String: TargetCredentialEvidence].self
        ) { group in
            for endpoint in endpoints {
                group.addTask {
                    let request = APIRequest<UserKeyExpiryDTO>(
                        path: "api/keys",
                        queryItems: [URLQueryItem(name: "name", value: endpoint)],
                        retryPolicy: .idempotent(maximumAttempts: 2)
                    )
                    do {
                        let response = try await restClient.send(request)
                        return (endpoint, Self.keyEvidence(response.expiresAt, fetchedAt: fetchedAt))
                    } catch LibreChatProtocolError.unauthorized {
                        throw LibreChatProtocolError.unauthorized
                    } catch {
                        AppLog.compatibility.error("User-key status unavailable; affected targets are disabled.")
                        return (endpoint, .unavailable)
                    }
                }
            }

            var result: [String: TargetCredentialEvidence] = [:]
            for try await (endpoint, evidence) in group {
                result[endpoint] = evidence
            }
            return result
        }
    }

    private static func keyEvidence(
        _ rawExpiry: String?,
        fetchedAt: Date
    ) -> TargetCredentialEvidence {
        guard let rawExpiry = rawExpiry?.trimmingCharacters(in: .whitespacesAndNewlines),
              !rawExpiry.isEmpty else { return .missing }
        if rawExpiry.lowercased() == "never" { return .available }

        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        guard let expiry = fractional.date(from: rawExpiry)
            ?? ISO8601DateFormatter().date(from: rawExpiry) else {
            return .unavailable
        }
        return expiry > fetchedAt ? .available : .expired
    }
}
