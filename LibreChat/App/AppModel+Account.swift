import Foundation
import LibreChatDomain
import LibreChatProtocol
import OSLog

extension AppModel {
    func beginTwoFactorSetup() async throws -> TwoFactorSetup {
        guard let activeRuntime else { throw LibreChatProtocolError.unauthorized }
        return try await activeRuntime.protocolRuntime.authSession.beginTwoFactorSetup()
    }

    func confirmTwoFactorSetup(code: String) async throws {
        guard let activeRuntime else { throw LibreChatProtocolError.unauthorized }
        let selectionEpoch = profileSelectionEpoch
        let originatingAccountID = user?.id
        try await activeRuntime.protocolRuntime.authSession.confirmTwoFactorSetup(code: code)
        await activeRuntime.protocolRuntime.authSession.updateTwoFactorStatus(true)
        // Another scene can switch profiles or accounts while the request is
        // suspended; the result must never mutate the new account's 2FA state.
        guard selectionEpoch == profileSelectionEpoch,
              user?.id == originatingAccountID else { return }
        updateTwoFactorStatus(true)
    }

    func regenerateBackupCodes(proof: TwoFactorProof) async throws -> [String] {
        guard let activeRuntime else { throw LibreChatProtocolError.unauthorized }
        return try await activeRuntime.protocolRuntime.authSession.regenerateBackupCodes(proof: proof)
    }

    func disableTwoFactor(proof: TwoFactorProof) async throws {
        guard let activeRuntime else { throw LibreChatProtocolError.unauthorized }
        let selectionEpoch = profileSelectionEpoch
        let originatingAccountID = user?.id
        try await activeRuntime.protocolRuntime.authSession.disableTwoFactor(proof: proof)
        await activeRuntime.protocolRuntime.authSession.updateTwoFactorStatus(false)
        guard selectionEpoch == profileSelectionEpoch,
              user?.id == originatingAccountID else { return }
        updateTwoFactorStatus(false)
    }

    /// Renames the account, then rereads the profile so every surface shows
    /// the name the server stored.
    func updateDisplayName(_ name: String) async throws {
        try await accountEdit { repository in try await repository.updateDisplayName(name) }
        // The rename landed; a failed profile refresh must not report it as failed.
        _ = try? await refreshAccountProfile()
    }

    func requestEmailChange(newEmail: String, currentPassword: String) async throws {
        try await accountEdit { repository in
            try await repository.requestEmailChange(newEmail: newEmail, currentPassword: currentPassword)
        }
    }

    /// Account edits are never replayed after a 401, so an expired session
    /// goes through the expiry flow, bound to the account that sent the edit.
    private func accountEdit(_ operation: (LibreChatRepository) async throws -> Void) async throws {
        guard let runtime = activeRuntime, !isOffline else {
            throw LibreChatProtocolError.unsupported("Connect to the server to change your account.")
        }
        let expire = expireSessionCallback()
        do {
            try await operation(runtime.repository)
        } catch LibreChatProtocolError.unauthorized {
            await expire()
            throw LibreChatProtocolError.unauthorized
        }
    }

    /// Passkeys are a local-account credential on LibreChat.
    var canManagePasskeys: Bool {
        let capabilities = compatibility?.capabilities ?? selectedServer?.capabilities
        return !isOffline && capabilities?.supportsPasskeys == true && user?.provider == "local"
    }

    var canChangeDisplayName: Bool {
        let capabilities = compatibility?.capabilities ?? selectedServer?.capabilities
        return !isOffline && capabilities?.authenticatedPolicyVerified == true
            && capabilities?.supportsNameChange == true
    }

    /// The web offers email changes to local accounts only, when the server
    /// allows them and can send the verification email.
    var canChangeEmail: Bool {
        let capabilities = compatibility?.capabilities ?? selectedServer?.capabilities
        return !isOffline && capabilities?.authenticatedPolicyVerified == true
            && capabilities?.supportsEmailChange == true
            && user?.provider == "local"
    }

    func refreshAccountProfile() async throws -> UserAccount {
        guard phase == .signedIn,
              !isOffline,
              let runtime = activeRuntime,
              let profile = selectedServer else {
            throw LibreChatProtocolError.unauthorized
        }
        let selectionEpoch = profileSelectionEpoch
        accountStateRevision &+= 1
        let revision = accountStateRevision
        let account = try await runtime.repository.accountProfile()
        try ensureCurrent(runtime: runtime, selectionEpoch: selectionEpoch)
        guard profile.id == selectedServer?.id,
              account.id == selectedServer?.accountIdentifier else {
            throw AccountProfileError.accountMismatch
        }
        let resolvedAccount = Self.accountWithResolvedAvatar(account, baseURL: profile.baseURL)
        // An overlapping avatar mutation supersedes this older read.
        guard revision == accountStateRevision else { return resolvedAccount }
        authenticationState = .authenticated(resolvedAccount)
        try await dependencies.cache.saveAccount(profileID: profile.id, account: resolvedAccount)
        return resolvedAccount
    }

    /// LibreChat reports the account avatar as a site-relative path
    /// (`/images/<file>`). Left unresolved, the URL has no scheme or host:
    /// plain image requests fail and every surface falls back to initials.
    /// Resolve it against the active server origin with the same policy used
    /// for target icons, so the authenticated image pipeline can fetch it.
    static func accountWithResolvedAvatar(_ account: UserAccount, baseURL: URL) -> UserAccount {
        var resolved = account
        guard let raw = account.avatarURL?.absoluteString
            .trimmingCharacters(in: .whitespacesAndNewlines),
            !raw.isEmpty else { return account }
        resolved.avatarURL = TargetIconURLPolicy(
            allowsInsecureLoopback: baseURL.scheme?.lowercased() == "http"
        ).resolve(raw, relativeTo: baseURL)?.url
        return resolved
    }

    /// Fetches raw bytes for a server-hosted entity image through the active
    /// profile's authenticated transport (see `LibreChatRepository.imageData`).
    func imageData(at url: URL) async throws -> Data {
        guard let repository = activeRuntime?.repository else {
            throw LibreChatProtocolError.unauthorized
        }
        // Relative content paths (message image_url) resolve against the
        // selected server's origin.
        if url.absoluteString.hasPrefix("/") {
            guard let baseURL = selectedServer?.baseURL else {
                throw LibreChatProtocolError.unauthorized
            }
            var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false)
            components?.path = url.path
            components?.query = url.query
            guard let absolute = components?.url else {
                throw LibreChatProtocolError.invalidResponse
            }
            return try await repository.imageData(at: absolute)
        }
        return try await repository.imageData(at: url)
    }

    func uploadAccountAvatar(_ upload: AccountAvatarUpload) async throws -> UserAccount {
        guard phase == .signedIn,
              !isOffline,
              let runtime = activeRuntime,
              let profile = selectedServer,
              let account = user else {
            throw LibreChatProtocolError.unauthorized
        }
        let selectionEpoch = profileSelectionEpoch
        let reconciledAccount = try await runtime.repository.uploadAccountAvatar(
            upload,
            previousAvatarURL: account.avatarURL
        )
        try ensureCurrent(runtime: runtime, selectionEpoch: selectionEpoch)
        guard profile.id == selectedServer?.id,
              reconciledAccount.id == selectedServer?.accountIdentifier else {
            throw AccountProfileError.accountMismatch
        }
        let resolvedAccount = Self.accountWithResolvedAvatar(reconciledAccount, baseURL: profile.baseURL)
        // The confirmed avatar supersedes any profile read captured before it.
        accountStateRevision &+= 1
        authenticationState = .authenticated(resolvedAccount)
        try await dependencies.cache.saveAccount(profileID: profile.id, account: resolvedAccount)
        return resolvedAccount
    }

    func deleteCurrentAccount(proof: TwoFactorProof?) async throws {
        guard canDeleteAccount,
              let runtime = activeRuntime,
              var profile = selectedServer,
              let accountID = profile.accountIdentifier else {
            throw AccountDeletionError.notPermitted
        }
        if user?.twoFactorEnabled == true {
            guard let proof,
                  !proof.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw AccountDeletionError.verificationRequired
            }
        }

        let selectionEpoch = profileSelectionEpoch
        let originatingAccountID = accountID
        try await runtime.repository.deleteAccount(proof: proof)
        try ensureCurrent(runtime: runtime, selectionEpoch: selectionEpoch)

        cancelGenerationRecovery()
        generationRecoverySignal = nil
        await runtime.repository.detachActiveStreams()
        // A same-profile account replacement across this suspension owns the
        // shared session; the stale deletion must not clear its credentials.
        guard selectionEpoch == profileSelectionEpoch,
              self.selectedServer?.accountIdentifier == originatingAccountID else { return }
        try? await runtime.protocolRuntime.authSession.clearAuthentication(clearCookies: true)
        guard selectionEpoch == profileSelectionEpoch,
              self.selectedServer?.accountIdentifier == originatingAccountID else { return }
        do {
            try await dependencies.cache.purge(profileID: profile.id, accountID: accountID)
        } catch {
            await hideCache(profileID: profile.id, accountID: accountID)
            AppLog.persistence.error("Deleted-account cache purge failed; the namespace was hidden.")
        }
        UnsentCanvasManifestStore.removeAll(
            profileID: profile.id.rawValue,
            accountID: accountID.rawValue
        )
        UploadManager.removeStagingDirectory(profileID: profile.id, accountID: accountID)
        await runtime.repository.resetInMemoryState()
        // Cleanup suspended past the earlier epoch check: if another scene
        // selected a different profile meanwhile, the deleted account's
        // manager must be torn down, but never the new profile's, and never
        // when a different account was installed on this same profile.
        guard selectionEpoch == profileSelectionEpoch,
              selectedServer?.accountIdentifier == originatingAccountID else { return }
        await uploadManager?.resetAfterCachePurge()
        // The reset drains cancelled upload tasks and suspends; revalidate
        // before the global mutations.
        guard selectionEpoch == profileSelectionEpoch,
              selectedServer?.accountIdentifier == originatingAccountID else { return }
        uploadManager = nil
        profile.accountIdentifier = nil
        if let capabilities = profile.capabilities {
            profile.capabilities = capabilities.failingClosedAuthenticatedPolicy()
        }
        selectedServer = profile
        compatibility = profile.capabilities.map {
            CompatibilityResult(supported: true, warnings: [], capabilities: $0)
        }
        replaceProfile(profile)
        try? await dependencies.cache.save(profile: profile, selected: true)
        authenticationState = .signedOut(profile.id)
        pendingTerms = nil
        notice = "Account deleted. Local data for that account was removed from this device."
        phase = .signedOut
    }

    private func updateTwoFactorStatus(_ enabled: Bool) {
        guard var user else { return }
        user.twoFactorEnabled = enabled
        authenticationState = .authenticated(user)
    }

    func recordMemoriesEnabled(
        _ enabled: Bool,
        profileID: ServerProfileID?,
        accountID: AccountID?
    ) async {
        guard var user, let selectedServer else { return }
        // A preference callback from a superseded profile must not corrupt
        // the active account's record.
        guard selectedServer.id == profileID, user.id == accountID else { return }
        user.memoriesEnabled = enabled
        authenticationState = .authenticated(user)
        try? await dependencies.cache.saveAccount(profileID: selectedServer.id, account: user)
    }
}
