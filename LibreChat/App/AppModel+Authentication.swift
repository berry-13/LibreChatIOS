import Foundation
import LibreChatDomain
import LibreChatProtocol

extension AppModel {
    func signIn(email: String, password: String) async throws {
        guard let activeRuntime else { throw LibreChatProtocolError.unsupported("Choose a server first.") }
        let selectionEpoch = profileSelectionEpoch
        isWorking = true
        notice = nil
        defer { isWorking = false }

        // Rapid taps or simultaneous windows can queue multiple sign-ins;
        // each login immediately installs its bearer, so only the first may
        // proceed.
        guard !isSigningIn else { return }
        isSigningIn = true
        defer { isSigningIn = false }

        switch try await activeRuntime.protocolRuntime.authSession.login(email: email, password: password) {
        case let .authenticated(session):
            try validateBrowserAuthenticationContext(
                profileID: selectedServer?.id ?? activeRuntime.profile.id,
                runtime: activeRuntime,
                selectionEpoch: selectionEpoch
            )
            try await accept(
                session: session,
                runtime: activeRuntime,
                replacingAccount: false,
                selectionEpoch: selectionEpoch
            )
        case let .requiresTwoFactor(challenge):
            try validateBrowserAuthenticationContext(
                profileID: selectedServer?.id ?? activeRuntime.profile.id,
                runtime: activeRuntime,
                selectionEpoch: selectionEpoch
            )
            authenticationState = .awaitingTwoFactor(challenge)
        }
    }

    func signIn(using method: AuthenticationMethod) async throws {
        guard supportsBrowserAuthentication,
              let profile = selectedServer,
              let runtime = activeRuntime else {
            throw LibreChatProtocolError.unsupported(
                "This server does not provide the mobile authorization-code extension."
            )
        }
        let selectionEpoch = profileSelectionEpoch
        isWorking = true
        notice = nil
        defer { isWorking = false }
        let configuration = try await runtime.repository.mobileAuthenticationConfiguration()
        try validateBrowserAuthenticationContext(
            profileID: profile.id,
            runtime: runtime,
            selectionEpoch: selectionEpoch
        )
        let grant = try await mobileAuthentication.authorize(
            profile: profile,
            provider: method,
            configuration: configuration
        )
        try validateBrowserAuthenticationContext(
            profileID: profile.id,
            runtime: runtime,
            selectionEpoch: selectionEpoch
        )
        let session = try await runtime.repository.exchangeMobileAuthorization(grant)
        try validateBrowserAuthenticationContext(
            profileID: profile.id,
            runtime: runtime,
            selectionEpoch: selectionEpoch
        )
        try await accept(
            session: session,
            runtime: runtime,
            replacingAccount: false,
            selectionEpoch: selectionEpoch
        )
    }

    /// Adopts a social/OAuth session completed inside the in-app web view:
    /// the harvested cookies seed the profile jar, and a refresh mints the
    /// native access token. Works against stock LibreChat servers without
    /// the mobile authorization-code extension.
    func adoptSocialSession(cookies: [StoredCookie]) async throws {
        guard let profile = selectedServer,
              let runtime = activeRuntime else {
            throw LibreChatProtocolError.unsupported("Choose a server first.")
        }
        guard !cookies.isEmpty else {
            throw LibreChatProtocolError.unauthorized
        }
        let selectionEpoch = profileSelectionEpoch
        isWorking = true
        notice = nil
        defer { isWorking = false }
        // Cookie replacement must happen only after ownership is confirmed:
        // a scene switching to another profile during the landing callback
        // would otherwise get A's harvested cookies installed over B's jar.
        try validateBrowserAuthenticationContext(
            profileID: profile.id,
            runtime: runtime,
            selectionEpoch: selectionEpoch
        )
        try await runtime.protocolRuntime.cookieJar.replace(with: cookies)
        try validateBrowserAuthenticationContext(
            profileID: profile.id,
            runtime: runtime,
            selectionEpoch: selectionEpoch
        )
        let session = try await runtime.protocolRuntime.authSession.refresh()
        try validateBrowserAuthenticationContext(
            profileID: profile.id,
            runtime: runtime,
            selectionEpoch: selectionEpoch
        )
        try await accept(
            session: session,
            runtime: runtime,
            replacingAccount: false,
            selectionEpoch: selectionEpoch
        )
    }

    private func validateBrowserAuthenticationContext(
        profileID: ServerProfileID,
        runtime: ProfileRuntime,
        selectionEpoch: Int
    ) throws {
        guard selectionEpoch == profileSelectionEpoch,
              selectedServer?.id == profileID,
              activeRuntime?.profile.id == runtime.profile.id else {
            throw CancellationError()
        }
    }

    func verifyTwoFactor(code: String, backupCode: Bool = false) async throws {
        guard let activeRuntime,
              case let .awaitingTwoFactor(challenge) = authenticationState else {
            throw LibreChatProtocolError.invalidResponse
        }
        let selectionEpoch = profileSelectionEpoch
        isWorking = true
        notice = nil
        defer { isWorking = false }

        let session = try await activeRuntime.protocolRuntime.authSession.verifyTwoFactor(
            temporaryToken: challenge.temporaryToken,
            code: backupCode ? "" : code,
            backupCode: backupCode ? code : nil
        )
        try validateBrowserAuthenticationContext(
            profileID: selectedServer?.id ?? activeRuntime.profile.id,
            runtime: activeRuntime,
            selectionEpoch: selectionEpoch
        )
        try await accept(
            session: session,
            runtime: activeRuntime,
            replacingAccount: false,
            selectionEpoch: selectionEpoch
        )
    }

    func requestPasswordReset(email: String) async throws -> PasswordResetRequestResult {
        guard canRequestPasswordReset, let repository = activeRuntime?.repository else {
            throw LibreChatProtocolError.unsupported(
                "Password recovery is not available on this server."
            )
        }
        return try await repository.requestPasswordReset(email: email)
    }

    func registerAccount(_ registration: AccountRegistration) async throws -> RegistrationResult {
        guard canRegisterAccount, let repository = activeRuntime?.repository else {
            throw LibreChatProtocolError.unsupported(
                registrationRequiresBrowserChallenge
                    ? "Registration requires this server’s browser challenge."
                    : "Registration is not available on this server."
            )
        }
        return try await repository.register(registration)
    }

    func resendEmailVerification(email: String) async throws -> EmailVerificationResendResult {
        guard canResendEmailVerification, let repository = activeRuntime?.repository else {
            throw LibreChatProtocolError.unsupported(
                "Email verification delivery is not available on this server."
            )
        }
        return try await repository.resendEmailVerification(email: email)
    }

    func acceptPendingTerms() async throws {
        guard pendingTerms != nil, let termsRuntime = activeRuntime else {
            throw LibreChatProtocolError.invalidResponse
        }
        let selectionEpoch = profileSelectionEpoch
        let originatingAccountID = selectedServer?.accountIdentifier
        _ = try await termsRuntime.repository.acceptTerms()
        // Another scene may have switched profiles or accounts whose own
        // terms flow is pending; only the originating acceptance clears it.
        guard selectionEpoch == profileSelectionEpoch,
              selectedServer?.accountIdentifier == originatingAccountID else { return }
        pendingTerms = nil
    }

    func declinePendingTerms() async {
        pendingTerms = nil
        await signOut()
    }

    func confirmAccountReplacement() async {
        guard let session = pendingAccountReplacement, let activeRuntime, let selectedServer else { return }
        let selectionEpoch = profileSelectionEpoch
        ServerEntityImageStore.removeAllCachedImages()
        FileImagePreviewStore.removeAllCachedImages()
        isWorking = true
        defer { isWorking = false }
        if let oldAccount = selectedServer.accountIdentifier {
            try? await dependencies.cache.purge(profileID: selectedServer.id, accountID: oldAccount)
        }
        do {
            try await accept(
                session: session,
                runtime: activeRuntime,
                replacingAccount: true,
                selectionEpoch: selectionEpoch
            )
        } catch {
            notice = error.userFacingMessage
        }
    }

    func cancelAccountReplacement() async {
        pendingAccountReplacement = nil
        generationRecoverySignal = nil
        ServerEntityImageStore.removeAllCachedImages()
        FileImagePreviewStore.removeAllCachedImages()
        let cancellingRuntime = activeRuntime
        let cancellingProfileID = selectedServer?.id
        let selectionEpoch = profileSelectionEpoch
        await cancellingRuntime?.protocolRuntime.authSession.logout()
        // A profile selected while the logout was suspended owns the shared
        // state; the stale cancellation must not sign it out.
        guard selectionEpoch == profileSelectionEpoch else { return }
        if let profileID = cancellingProfileID {
            authenticationState = .signedOut(profileID)
        }
        phase = .signedOut
    }

    func cancelTwoFactor() {
        authenticationState = .signedOut(selectedServer?.id)
    }
}
