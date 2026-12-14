import Foundation
import LibreChatDomain
import LibreChatProtocol

extension LibreChatRepository {
    // MARK: - Account profile

    func updateDisplayName(_ name: String) async throws {
        _ = try activeAccountID()
        _ = try await runtime.restClient.send(LibreChatAccountProfileAPI.updateName(name))
    }

    func requestEmailChange(newEmail: String, currentPassword: String) async throws {
        _ = try activeAccountID()
        _ = try await runtime.restClient.send(
            LibreChatAccountProfileAPI.requestEmailChange(newEmail: newEmail, currentPassword: currentPassword)
        )
    }

    func accountProfile() async throws -> UserAccount {
        let requestedProfileID = profile.id
        let requestedAccountID = try activeAccountID()
        let dto = try await runtime.restClient.send(LibreChatAccountProfileAPI.profile())
        let user = try dto.domainModel()
        guard profile.id == requestedProfileID,
              accountID == requestedAccountID,
              user.id == requestedAccountID else {
            throw AccountProfileError.accountMismatch
        }
        return user
    }

    func uploadAccountAvatar(
        _ upload: AccountAvatarUpload,
        previousAvatarURL: URL?
    ) async throws -> UserAccount {
        let requestedProfileID = profile.id
        let requestedAccountID = try activeAccountID()
        let configuredLimit: Int64?
        do {
            let configuration = try await runtime.restClient.send(
                APIRequest<FileConfigurationDTO>(
                    path: "api/files/config",
                    authorization: .bearer,
                    retryPolicy: .idempotent(maximumAttempts: 2)
                )
            )
            // The raw config expresses size limits in MB (e.g. `2` for
            // 2 MiB); convert to bytes exactly like the upload path does.
            configuredLimit = configuration.mergedWithByteUnitsAndDefaults().avatarSizeLimit
        } catch {
            configuredLimit = nil
        }
        let maximumBytes: Int
        if let configuredLimit,
           configuredLimit >= 0,
           configuredLimit <= Int64(Int.max) {
            maximumBytes = Int(configuredLimit)
        } else {
            maximumBytes = LibreChatAccountProfileAPI.maximumAvatarBytes
        }
        let request = try LibreChatAccountProfileAPI.uploadAvatar(
            upload,
            boundary: "LibreChatAvatar-\(UUID().uuidString)",
            maximumBytes: maximumBytes
        )

        do {
            // This is deliberately raw and one-shot. A malformed 2xx body,
            // cancellation, or lost response can follow a committed upload;
            // none of those cases may replay the multipart request.
            let response = try await runtime.restClient.rawResponse(
                method: request.method,
                path: request.path,
                pathComponents: request.pathComponents,
                queryItems: request.queryItems,
                headers: request.headers,
                body: request.body,
                authorized: request.authorization == .bearer,
                retryPolicy: request.retryPolicy
            )
            try ensureAccountProfileScope(
                profileID: requestedProfileID,
                accountID: requestedAccountID
            )
            let dto = try JSONDecoder().decode(AccountAvatarResponseDTO.self, from: response.data)
            _ = try dto.domainURL(relativeTo: profile.baseURL)
        } catch is CancellationError {
            return try await reconcileAvatarUpload(
                previousAvatarURL: previousAvatarURL,
                profileID: requestedProfileID,
                accountID: requestedAccountID
            )
        } catch LibreChatProtocolError.unauthorized {
            // A 401 is definitive for this request and must reach the auth
            // boundary; do not mask it with a reconciliation GET.
            throw LibreChatProtocolError.unauthorized
        } catch let error as LibreChatProtocolError {
            guard Self.avatarMutationIsUncertain(error) else { throw error }
            return try await reconcileAvatarUpload(
                previousAvatarURL: previousAvatarURL,
                profileID: requestedProfileID,
                accountID: requestedAccountID
            )
        } catch let error as AccountProfileError {
            // A profile/account switch after dispatch is a fencing failure,
            // not evidence that the new runtime's account changed avatar.
            if error == .accountMismatch { throw error }
            return try await reconcileAvatarUpload(
                previousAvatarURL: previousAvatarURL,
                profileID: requestedProfileID,
                accountID: requestedAccountID
            )
        } catch {
            // A successful HTTP response with an invalid/malformed body is
            // also post-dispatch ambiguity. Reconcile instead of reposting.
            return try await reconcileAvatarUpload(
                previousAvatarURL: previousAvatarURL,
                profileID: requestedProfileID,
                accountID: requestedAccountID
            )
        }

        return try await reconcileAvatarUpload(
            previousAvatarURL: previousAvatarURL,
            profileID: requestedProfileID,
            accountID: requestedAccountID
        )
    }

    private func reconcileAvatarUpload(
        previousAvatarURL: URL?,
        profileID requestedProfileID: ServerProfileID,
        accountID requestedAccountID: AccountID
    ) async throws -> UserAccount {
        do {
            let account = try await accountProfile()
            try ensureAccountProfileScope(
                profileID: requestedProfileID,
                accountID: requestedAccountID
            )
            // The server reports its avatar as a site-relative path while the
            // app model carries a resolved absolute URL; both sides are
            // normalized against the profile base so an unchanged avatar
            // cannot masquerade as a change and flip the outcome to unknown.
            let resolvedAccountAvatar = Self.resolvingSiteRelativeURL(
                account.avatarURL,
                baseURL: profile.baseURL
            )
            guard Self.avatarIdentity(resolvedAccountAvatar) != Self.avatarIdentity(previousAvatarURL) else {
                throw AccountProfileError.avatarOutcomeUnknown
            }
            return account
        } catch LibreChatProtocolError.unauthorized {
            throw LibreChatProtocolError.unauthorized
        } catch let error as AccountProfileError {
            throw error
        } catch {
            throw AccountProfileError.avatarOutcomeUnknown
        }
    }

    private func ensureAccountProfileScope(
        profileID requestedProfileID: ServerProfileID,
        accountID requestedAccountID: AccountID
    ) throws {
        guard profile.id == requestedProfileID,
              accountID == requestedAccountID else {
            throw AccountProfileError.accountMismatch
        }
    }

    private static func avatarMutationIsUncertain(_ error: LibreChatProtocolError) -> Bool {
        switch error {
        case .transport, .decoding, .invalidResponse, .serverNotReady:
            true
        case let .httpStatus(status, _, _) where status >= 500:
            true
        default:
            false
        }
    }

    /// Signed S3 URLs can rotate their query string during a normal GET. Do
    /// not mistake that URL refresh for proof that this upload committed.
    private static func avatarIdentity(_ url: URL?) -> String? {
        guard let url else { return nil }
        var components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        components?.query = nil
        components?.fragment = nil
        return components?.string
    }

    /// Server avatar fields are site-relative paths (`/images/...`); the app
    /// model resolves them against the profile base. This gives comparisons
    /// one canonical, absolute form.
    private static func resolvingSiteRelativeURL(_ url: URL?, baseURL: URL) -> URL? {
        guard let url, url.host == nil, !url.path.isEmpty else { return url }
        return baseURL.appending(path: url.path)
    }

    func deleteAccount(proof: TwoFactorProof?) async throws {
        let requestedProfileID = profile.id
        let requestedAccountID = try activeAccountID()
        let request = try LibreChatAccountProfileAPI.deleteAccount(proof: proof)
        do {
            let response = try await runtime.restClient.send(request)
            guard profile.id == requestedProfileID,
                  accountID == requestedAccountID else {
                throw AccountDeletionError.outcomeUnknown
            }
            try response.validateConfirmation()
        } catch is CancellationError {
            throw AccountDeletionError.outcomeUnknown
        } catch LibreChatProtocolError.unauthorized {
            throw LibreChatProtocolError.unauthorized
        } catch let error as LibreChatProtocolError {
            switch error {
            case let .httpStatus(status, _, _) where status == 400:
                throw AccountDeletionError.verificationRejected
            case let .httpStatus(status, _, _) where status == 403:
                throw AccountDeletionError.notPermitted
            case let .httpStatus(status, _, _) where status >= 500:
                throw AccountDeletionError.outcomeUnknown
            case .transport, .decoding, .invalidResponse:
                throw AccountDeletionError.outcomeUnknown
            default:
                throw error
            }
        }
    }
}
