import Foundation
import LibreChatDomain
import LibreChatProtocol
import OSLog

extension AppModel {
    func signOut() async {
        guard let selectedServer, let signingOutRuntime = activeRuntime else { return }
        let originatingAccountID = selectedServer.accountIdentifier
        let selectionEpoch = profileSelectionEpoch
        ServerEntityImageStore.removeAllCachedImages()
        FileImagePreviewStore.removeAllCachedImages()
        isWorking = true
        cancelGenerationRecovery()
        generationRecoverySignal = nil
        await signingOutRuntime.repository.endSession()
        // A same-profile account replacement during the detach suspension
        // owns the shared session; the stale sign-out must not log it out.
        // Compare the LIVE selection, not the entry-time snapshot.
        guard self.selectedServer?.accountIdentifier == originatingAccountID else {
            isWorking = false
            return
        }
        await signingOutRuntime.protocolRuntime.authSession.logout()
        if let accountID = selectedServer.accountIdentifier {
            await hideCache(profileID: selectedServer.id, accountID: accountID)
            UploadManager.removeStagingDirectory(profileID: selectedServer.id, accountID: accountID)
            UnsentCanvasManifestStore.removeAll(
                profileID: selectedServer.id.rawValue,
                accountID: accountID.rawValue
            )
        }
        // Another scene switching servers mid-logout must not tear down the
        // newly selected session's state. The stale sign-out owned the busy
        // flag; abandoning it must release that flag or the setup screen
        // stays disabled.
        guard selectionEpoch == profileSelectionEpoch,
              self.selectedServer?.accountIdentifier == originatingAccountID else {
            isWorking = false
            return
        }
        authenticationState = .signedOut(selectedServer.id)
        await uploadManager?.resetAfterCachePurge()
        // The reset drains cancelled tasks and suspends; revalidate before
        // mutating the shared selection state. This stale sign-out owns the
        // busy flag, so abandoning it must release that too.
        guard selectionEpoch == profileSelectionEpoch else {
            isWorking = false
            return
        }
        uploadManager = nil
        pendingAccountReplacement = nil
        pendingTerms = nil
        isWorking = false
        phase = .signedOut
    }

    /// Builds an expiry callback bound to the profile selected at creation
    /// time: a 401 raised by a superseded session must never tear down the
    /// newly selected one.
    func expireSessionCallback() -> @MainActor () async -> Void {
        let originatingProfileID = selectedServer?.id
        let originatingAccountID = selectedServer?.accountIdentifier
        return { [weak self] in
            await self?.expireSession(
                for: originatingProfileID,
                originatingAccountID: originatingAccountID
            )
        }
    }

    func expireSession(
        for originatingProfileID: ServerProfileID? = nil,
        originatingAccountID: AccountID? = nil
    ) async {
        guard let selectedServer, let expiringRuntime = activeRuntime else { return }
        let expiringUploadManager = uploadManager
        let selectionEpoch = profileSelectionEpoch
        // A late 401 raised by a profile or account the user already switched
        // away from must never tear down the newly selected session.
        if let originatingProfileID, originatingProfileID != selectedServer.id { return }
        // Unbound callers (plain 401s) bind to the account that was current
        // at entry; bound callers keep their captured coordinate.
        let effectiveAccountID = originatingAccountID ?? selectedServer.accountIdentifier
        if let effectiveAccountID, selectedServer.accountIdentifier != effectiveAccountID { return }
        cancelGenerationRecovery()
        generationRecoverySignal = nil
        await expiringRuntime.repository.endSession()
        // Ownership can also change across each suspension: read the LIVE
        // selection, not the entry-time snapshot.
        guard self.selectedServer?.accountIdentifier == effectiveAccountID else { return }
        try? await expiringRuntime.protocolRuntime.authSession.clearAuthentication(clearCookies: true)
        guard self.selectedServer?.accountIdentifier == effectiveAccountID else { return }
        if let accountID = selectedServer.accountIdentifier {
            await hideCache(profileID: selectedServer.id, accountID: accountID)
            UploadManager.removeStagingDirectory(profileID: selectedServer.id, accountID: accountID)
            UnsentCanvasManifestStore.removeAll(
                profileID: selectedServer.id.rawValue,
                accountID: accountID.rawValue
            )
        }
        // Every lookup after a suspension must stay bound to the session
        // that actually expired.
        guard selectionEpoch == profileSelectionEpoch else { return }
        authenticationState = .signedOut(selectedServer.id)
        await expiringUploadManager?.resetAfterCachePurge()
        // Same post-drain revalidation as signOut.
        guard selectionEpoch == profileSelectionEpoch else { return }
        uploadManager = nil
        pendingTerms = nil
        notice = "Your session expired. Sign in to continue."
        phase = .signedOut
    }

    func accept(
        session: AuthenticatedSession,
        runtime: ProfileRuntime,
        replacingAccount: Bool,
        selectionEpoch: Int? = nil,
        isSignIn: Bool = false
    ) async throws {
        try ensureCurrent(runtime: runtime, selectionEpoch: selectionEpoch)
        guard var profile = selectedServer else { throw LibreChatProtocolError.invalidResponse }
        generationRecoverySignal = nil
        if let existing = profile.accountIdentifier,
           existing != session.user.id,
           !replacingAccount {
            pendingAccountReplacement = session
            authenticationState = .signedOut(profile.id)
            phase = .signedOut
            return
        }

        profile.accountIdentifier = session.user.id
        selectedServer = profile
        pendingAccountReplacement = nil
        pendingTerms = nil
        // The avatar filepath is resolved against this server's origin
        // before the account is persisted, so every avatar surface (account
        // button, Settings) fetches a complete, authenticated URL.
        let resolvedUser = Self.accountWithResolvedAvatar(session.user, baseURL: profile.baseURL)
        await runtime.repository.activate(account: session.user)
        try ensureCurrent(runtime: runtime, selectionEpoch: selectionEpoch)
        do {
            let authenticatedCompatibility = try await runtime.repository.discoverCapabilities(
                authenticated: true
            )
            try ensureCurrent(runtime: runtime, selectionEpoch: selectionEpoch)
            compatibility = authenticatedCompatibility
            profile.capabilities = authenticatedCompatibility.capabilities
            selectedServer = profile
        } catch LibreChatProtocolError.unauthorized {
            throw LibreChatProtocolError.unauthorized
        } catch {
            try ensureCurrent(runtime: runtime, selectionEpoch: selectionEpoch)
            let capabilities = (profile.capabilities ?? ServerCapabilities())
                .failingClosedAuthenticatedPolicy()
            compatibility = CompatibilityResult(
                supported: true,
                warnings: [.featureUnavailable("Authenticated server policy")],
                capabilities: capabilities
            )
            profile.capabilities = capabilities
            selectedServer = profile
            notice = "You are signed in, but some features could not be loaded. Try again in Settings."
        }
        pendingTerms = nil
        if let terms = profile.capabilities?.publicLegal?.termsOfService,
           terms.requiresAcceptance {
            do {
                let status = try await runtime.repository.termsAcceptanceStatus()
                if !status.accepted { pendingTerms = terms }
            } catch {
                // Match LibreChat's web behavior: a failed optional terms
                // status lookup must not leave a newly authenticated session
                // half-installed. Authorization remains authoritative on the
                // next protected request.
                AppLog.authentication.error("Terms acceptance status could not be loaded.")
            }
        }
        let uploadManager = UploadManager(
            profileID: profile.id,
            accountID: session.user.id,
            runtime: runtime.protocolRuntime,
            cache: dependencies.cache
        )
        // Install before restoring: a selection that supersedes this one
        // during the suspending restore discovers the manager here and drains
        // it, so no restored upload dispatches after ownership was lost.
        self.uploadManager = uploadManager
        do {
            try ensureCurrent(runtime: runtime, selectionEpoch: selectionEpoch)
        } catch {
            await uploadManager.resetAfterCachePurge()
            self.uploadManager = nil
            throw error
        }
        await uploadManager.restore()
        try ensureCurrent(runtime: runtime, selectionEpoch: selectionEpoch)
        try await dependencies.cache.saveAccount(profileID: profile.id, account: resolvedUser)
        try ensureCurrent(runtime: runtime, selectionEpoch: selectionEpoch)
        try await dependencies.cache.save(profile: profile, selected: true)
        try ensureCurrent(runtime: runtime, selectionEpoch: selectionEpoch)
        replaceProfile(profile)
        authenticationState = .authenticated(resolvedUser)
        // Whoever has just signed in has shown who they are.
        if isSignIn { isAppLocked = false }
        phase = .signedIn
        AppLog.authentication.notice("Authenticated session committed to app state.")
        startGenerationRecovery(
            repository: runtime.repository,
            profileID: profile.id,
            accountID: session.user.id
        )
    }

    func refreshAuthenticatedServerPolicy() async {
        guard phase == .signedIn,
              !isRefreshingServerPolicy,
              let runtime = activeRuntime,
              var profile = selectedServer,
              profile.accountIdentifier != nil else { return }

        let selectionEpoch = profileSelectionEpoch
        let originatingAccountID = profile.accountIdentifier
        let wasUnavailable = authenticatedServerPolicyUnavailable
        isRefreshingServerPolicy = true
        defer {
            if selectionEpoch == profileSelectionEpoch {
                isRefreshingServerPolicy = false
            }
        }

        do {
            let result = try await runtime.repository.discoverCapabilities(authenticated: true)
            try ensureCurrent(runtime: runtime, selectionEpoch: selectionEpoch)
            // Same-profile account replacement during the refresh must not
            // receive A's refreshed policy projection.
            guard selectedServer?.accountIdentifier == originatingAccountID else { return }
            profile.capabilities = result.capabilities
            selectedServer = profile
            compatibility = result
            replaceProfile(profile)
            try? await dependencies.cache.save(profile: profile, selected: true)
            if wasUnavailable { notice = nil }
        } catch LibreChatProtocolError.unauthorized {
            // A 401 belonging to a superseded account must not sign out the
            // account now installed on this profile.
            guard selectedServer?.accountIdentifier == originatingAccountID else { return }
            await invalidateSession(
                for: profile,
                runtime: runtime,
                selectionEpoch: selectionEpoch,
                originatingAccountID: originatingAccountID
            )
        } catch {
            guard selectionEpoch == profileSelectionEpoch,
                  selectedServer?.id == profile.id,
                  selectedServer?.accountIdentifier == originatingAccountID else { return }
            let capabilities = (profile.capabilities ?? ServerCapabilities())
                .failingClosedAuthenticatedPolicy()
            profile.capabilities = capabilities
            selectedServer = profile
            compatibility = CompatibilityResult(
                supported: true,
                warnings: [.featureUnavailable("Authenticated server policy")],
                capabilities: capabilities
            )
            replaceProfile(profile)
            try? await dependencies.cache.save(profile: profile, selected: true)
            notice = "Some features could still not be loaded. Check your connection and try again."
        }
    }

    func ensureCurrent(
        runtime: ProfileRuntime,
        selectionEpoch: Int?
    ) throws {
        guard selectedServer?.id == runtime.profile.id,
              activeRuntime?.profile.id == runtime.profile.id,
              selectionEpoch.map({ $0 == profileSelectionEpoch }) ?? true else {
            throw CancellationError()
        }
    }

    /// Finite, redacted label for restore-failure logging: the full protocol
    /// error can embed server-supplied strings that must not reach the
    /// persistent OS log verbatim.
    static func sessionRestoreFailureLabel(_ error: LibreChatProtocolError) -> String {
        switch error {
        case .invalidResponse: "invalidResponse"
        case .unauthorized: "unauthorized"
        case let .httpStatus(status, _, _): "httpStatus(\(status))"
        case .serverNotReady: "serverNotReady"
        case .generationConflict: "generationConflict"
        case .decoding: "decoding"
        case .encoding: "encoding"
        case .transport: "transport"
        case .unsupported: "unsupported"
        case .keychain: "keychain"
        case .responseTooLarge: "responseTooLarge"
        }
    }

    func invalidateSession(
        for profile: ServerProfile,
        runtime: ProfileRuntime,
        selectionEpoch: Int,
        originatingAccountID: AccountID? = nil
    ) async {
        await runtime.repository.endSession()
        guard selectedServer?.id != profile.id
                || selectedServer?.accountIdentifier == profile.accountIdentifier else { return }
        try? await runtime.protocolRuntime.authSession.clearAuthentication(clearCookies: true)
        generationRecoverySignal = nil
        if let accountID = profile.accountIdentifier {
            await hideCache(profileID: profile.id, accountID: accountID)
        }
        // A same-profile account replacement across these suspensions owns
        // the shared session; the stale invalidation must not sign it out.
        guard selectionEpoch == profileSelectionEpoch,
              selectedServer?.id == profile.id,
              selectedServer?.accountIdentifier == profile.accountIdentifier else { return }
        authenticationState = .signedOut(profile.id)
        phase = .signedOut
    }

    func hideCache(profileID: ServerProfileID, accountID: AccountID) async {
        do {
            try await dependencies.cache.setCacheVisible(
                false,
                profileID: profileID,
                accountID: accountID
            )
        } catch {
            // If visibility metadata cannot be persisted, deletion is safer than
            // exposing signed-out data through a later offline restoration.
            do {
                try await dependencies.cache.purge(profileID: profileID, accountID: accountID)
            } catch {
                AppLog.persistence.fault("Signed-out cache could not be hidden or purged.")
            }
        }
    }

    func updateSelectedCapabilities(_ capabilities: ServerCapabilities) {
        guard var profile = selectedServer else { return }
        profile.capabilities = capabilities
        selectedServer = profile
        replaceProfile(profile)
    }
}
