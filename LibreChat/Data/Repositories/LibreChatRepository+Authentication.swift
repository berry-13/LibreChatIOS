import Foundation
import LibreChatDomain
import LibreChatProtocol

extension LibreChatRepository {
    func mobileAuthenticationConfiguration() async throws -> MobileAuthenticationConfigDTO {
        let request = APIRequest<MobileAuthenticationConfigDTO>(
            path: "api/auth/mobile/config",
            authorization: .none,
            retryPolicy: .idempotent(maximumAttempts: 1)
        )
        return try await runtime.restClient.send(request)
    }

    func exchangeMobileAuthorization(_ grant: MobileAuthorizationGrant) async throws -> AuthenticatedSession {
        let payload = MobileTokenExchangeRequestDTO(
            code: grant.code,
            codeVerifier: grant.verifier,
            redirectURI: grant.redirectURI.absoluteString
        )
        let request = try APIRequest<MobileTokenResponseDTO>(
            path: "api/auth/mobile/token",
            body: payload,
            authorization: .none,
            retryPolicy: .never
        )
        let session = try await runtime.restClient.send(request).domainModel()
        await runtime.authSession.setAuthenticated(session)
        activate(account: session.user)
        return session
    }

    func healthCheck() async throws {
        let response = try await runtime.restClient.rawResponse(
            method: .get,
            path: "health",
            authorized: false
        )
        let value = String(decoding: response.data, as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard value.caseInsensitiveCompare("OK") == .orderedSame else {
            throw LibreChatProtocolError.unsupported(
                "That address responded, but it does not look like a LibreChat server. Check it and try again."
            )
        }
    }

    func requestPasswordReset(email: String) async throws -> PasswordResetRequestResult {
        let response = try await runtime.restClient.send(
            LibreChatAccountAccessAPI.requestPasswordReset(email: email)
        )
        return response.domainModel()
    }

    func register(_ registration: AccountRegistration) async throws -> RegistrationResult {
        try await runtime.restClient.send(
            LibreChatAccountAccessAPI.register(registration)
        ).domainModel()
    }

    func completePasswordReset(
        _ completion: PasswordResetCompletion
    ) async throws -> PasswordResetCompletionResult {
        try await runtime.restClient.send(
            LibreChatAccountAccessAPI.completePasswordReset(completion)
        ).domainModel()
    }

    func verifyEmail(_ verification: EmailVerification) async throws -> EmailVerificationResult {
        try await runtime.restClient.send(
            LibreChatAccountAccessAPI.verifyEmail(verification)
        ).domainModel()
    }

    func resendEmailVerification(email: String) async throws -> EmailVerificationResendResult {
        try await runtime.restClient.send(
            LibreChatAccountAccessAPI.resendEmailVerification(email: email)
        ).domainModel()
    }

    func termsAcceptanceStatus() async throws -> TermsAcceptanceStatus {
        try await runtime.restClient.send(
            LibreChatAccountAccessAPI.termsAcceptanceStatus()
        ).domainModel()
    }

    func acceptTerms() async throws -> TermsAcceptanceStatus {
        try await runtime.restClient.send(
            LibreChatAccountAccessAPI.acceptTerms()
        ).domainModel()
    }
}
