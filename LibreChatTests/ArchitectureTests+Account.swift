import LibreChatDomain
import LibreChatProtocol
import XCTest
@testable import LibreChat

extension ArchitectureTests {
    func testAuthenticatedCapabilitiesExposeSharedLinkFlags() async throws {
        RepositoryURLProtocolStub.handler = { request in
            switch request.url?.path {
            case "/api/config":
                XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer token")
                return (
                    Self.response(for: request, status: 200),
                    Data(#"{"sharedLinksEnabled":true,"publicSharedLinksEnabled":false,"sharedLinksSnapshotFilesEnabled":true,"allowAccountDeletion":true}"#.utf8)
                )
            case "/api/auth/mobile/config":
                return (Self.response(for: request, status: 404), Data(#"{"error":"Not installed"}"#.utf8))
            case "/api/endpoints":
                XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer token")
                return (
                    Self.response(for: request, status: 200),
                    Data(#"{"agents":{"disableBuilder":false},"openAI":{}}"#.utf8)
                )
            case "/api/roles/member":
                XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer token")
                return (
                    Self.response(for: request, status: 200),
                    Data(#"{"name":"member","permissions":{"BOOKMARKS":{"USE":true},"AGENTS":{"USE":true,"CREATE":true},"MCP_SERVERS":{"USE":true},"MEMORIES":{"USE":true,"READ":true}}}"#.utf8)
                )
            case "/api/files/speech/config/get":
                XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer token")
                return (
                    Self.response(for: request, status: 200),
                    Data(#"{"sttExternal":false,"ttsExternal":false}"#.utf8)
                )
            default:
                XCTFail("Unexpected capability request: \(request.url?.absoluteString ?? "nil")")
                return (Self.response(for: request, status: 500), Data())
            }
        }
        let (repository, _) = try await makeRepository()
        await repository.activate(account: UserAccount(
            id: AccountID(rawValue: "account"),
            role: "member"
        ))

        let result = try await repository.discoverCapabilities(authenticated: true)

        XCTAssertEqual(result.capabilities.supportsSharedLinks, true)
        XCTAssertEqual(result.capabilities.supportsPublicSharedLinks, false)
        XCTAssertEqual(result.capabilities.supportsSharedLinkFileSnapshots, true)
        XCTAssertEqual(result.capabilities.supportsAccountDeletion, true)
        XCTAssertEqual(result.capabilities.supportsBookmarks, true)
        XCTAssertEqual(result.capabilities.authenticatedPolicyVerified, true)
        XCTAssertTrue(result.capabilities.supportsAgents)
        XCTAssertEqual(
            result.capabilities.agentPermissions,
            AgentPermissions(use: true, create: true)
        )
        XCTAssertTrue(result.capabilities.supportsMCP)
        XCTAssertTrue(result.capabilities.supportsMemories)
    }

    func testAccountProfileReadRequiresTheExactActiveAccountIdentity() async throws {
        RepositoryURLProtocolStub.handler = { request in
            XCTAssertEqual(request.httpMethod, "GET")
            XCTAssertEqual(request.url?.path, "/api/user")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer token")
            return (
                Self.response(for: request, status: 200),
                Data(#"{"id":"account","name":"Berry","email":"berry@example.com","twoFactorEnabled":true,"unknown":"ignored"}"#.utf8)
            )
        }
        let (repository, _) = try await makeRepository()

        let profile = try await repository.accountProfile()

        XCTAssertEqual(profile.id.rawValue, "account")
        XCTAssertEqual(profile.name, "Berry")
        XCTAssertEqual(profile.email, "berry@example.com")
        XCTAssertEqual(profile.twoFactorEnabled, true)

        RepositoryURLProtocolStub.handler = { request in
            (
                Self.response(for: request, status: 200),
                Data(#"{"id":"different-account","name":"Other"}"#.utf8)
            )
        }
        do {
            _ = try await repository.accountProfile()
            XCTFail("A different account must never replace the active profile identity")
        } catch let error as AccountProfileError {
            XCTAssertEqual(error, .accountMismatch)
        }
    }

    func testAccountAvatarUsesOneMultipartRequestAndResolvesTheReturnedProfileURL() async throws {
        let recorder = AccountRequestRecorder()
        RepositoryURLProtocolStub.handler = { request in
            switch (request.httpMethod, request.url?.path) {
            case ("GET", "/api/files/config"):
                return (
                    Self.response(for: request, status: 200),
                    Data(#"{"avatarSizeLimit":2097152}"#.utf8)
                )
            case ("POST", "/api/files/images/avatar"):
                recorder.record(request)
                XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer token")
                let body = try Self.bodyData(for: request)
                let wire = String(decoding: body, as: UTF8.self)
                XCTAssertTrue(wire.contains("name=\"manual\"\r\n\r\ntrue"))
                XCTAssertTrue(wire.contains("filename=\"avatar.png\""))
                return (
                    Self.response(for: request, status: 200),
                    Data(#"{"url":"/images/profile.png"}"#.utf8)
                )
            case ("GET", "/api/user"):
                return (
                    Self.response(for: request, status: 200),
                    Data(#"{"id":"account","avatar":"https://chat.example.com/images/profile.png?manual=true"}"#.utf8)
                )
            default:
                XCTFail("Unexpected account-avatar request")
                return (Self.response(for: request, status: 404), Data())
            }
        }
        let (repository, _) = try await makeRepository()
        let png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x01])

        let account = try await repository.uploadAccountAvatar(
            AccountAvatarUpload(data: png, mimeType: "image/png"),
            previousAvatarURL: URL(string: "https://chat.example.com/images/old.png")
        )

        XCTAssertEqual(account.avatarURL?.absoluteString, "https://chat.example.com/images/profile.png?manual=true")
        XCTAssertEqual(recorder.count, 1)
    }

    func testAccountAvatarLostResponseReconcilesChangedAvatarWithoutReposting() async throws {
        let recorder = AccountRequestRecorder()
        RepositoryURLProtocolStub.handler = { request in
            switch (request.httpMethod, request.url?.path) {
            case ("GET", "/api/files/config"):
                return (
                    Self.response(for: request, status: 200),
                    Data(#"{"avatarSizeLimit":2097152}"#.utf8)
                )
            case ("POST", "/api/files/images/avatar"):
                recorder.record(request)
                throw URLError(.networkConnectionLost)
            case ("GET", "/api/user"):
                return (
                    Self.response(for: request, status: 200),
                    Data(#"{"id":"account","avatar":"https://chat.example.com/images/new.png"}"#.utf8)
                )
            default:
                XCTFail("Unexpected account-avatar request")
                return (Self.response(for: request, status: 404), Data())
            }
        }
        let (repository, _) = try await makeRepository()
        let png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x01])

        let account = try await repository.uploadAccountAvatar(
            AccountAvatarUpload(data: png, mimeType: "image/png"),
            previousAvatarURL: URL(string: "https://chat.example.com/images/old.png")
        )

        XCTAssertEqual(account.avatarURL?.path, "/images/new.png")
        XCTAssertEqual(recorder.count, 1)
    }

    func testAccountAvatarUnchangedAuthoritativeAvatarIsFiniteUnknownWithoutRepost() async throws {
        let recorder = AccountRequestRecorder()
        RepositoryURLProtocolStub.handler = { request in
            switch (request.httpMethod, request.url?.path) {
            case ("GET", "/api/files/config"):
                return (
                    Self.response(for: request, status: 200),
                    Data(#"{"avatarSizeLimit":2097152}"#.utf8)
                )
            case ("POST", "/api/files/images/avatar"):
                recorder.record(request)
                throw URLError(.networkConnectionLost)
            case ("GET", "/api/user"):
                return (
                    Self.response(for: request, status: 200),
                    Data(#"{"id":"account","avatar":"https://chat.example.com/images/old.png?rotated=2"}"#.utf8)
                )
            default:
                XCTFail("Unexpected account-avatar request")
                return (Self.response(for: request, status: 404), Data())
            }
        }
        let (repository, _) = try await makeRepository()
        let png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x01])

        do {
            _ = try await repository.uploadAccountAvatar(
                AccountAvatarUpload(data: png, mimeType: "image/png"),
                previousAvatarURL: URL(string: "https://chat.example.com/images/old.png?rotated=1")
            )
            XCTFail("An unchanged avatar cannot prove that the upload committed")
        } catch let error as AccountProfileError {
            XCTAssertEqual(error, .avatarOutcomeUnknown)
        }
        XCTAssertEqual(recorder.count, 1)
    }

    func testAccountDeletionIsOneShotAndLostDeliveryBecomesOutcomeUnknown() async throws {
        let recorder = AccountRequestRecorder()
        RepositoryURLProtocolStub.handler = { request in
            recorder.record(request)
            XCTAssertEqual(request.httpMethod, "DELETE")
            XCTAssertEqual(request.url?.path, "/api/user/delete")
            let body = try Self.bodyData(for: request)
            let object = try XCTUnwrap(
                JSONSerialization.jsonObject(with: body) as? [String: String]
            )
            XCTAssertEqual(object, ["backupCode": "one-use-code"])
            throw URLError(.networkConnectionLost)
        }
        let (repository, _) = try await makeRepository()

        do {
            try await repository.deleteAccount(proof: .backupCode("one-use-code"))
            XCTFail("Lost deletion delivery must remain outcome-unknown")
        } catch let error as AccountDeletionError {
            XCTAssertEqual(error, .outcomeUnknown)
        }
        XCTAssertEqual(recorder.count, 1)
    }

    func testRepositoryAccountAccessAndTermsUseExactAuthorizationBoundaries() async throws {
        RepositoryURLProtocolStub.handler = { request in
            switch (request.httpMethod, request.url?.path) {
            case ("POST", "/api/auth/register"):
                XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
                let body = try JSONSerialization.jsonObject(
                    with: Self.bodyData(for: request)
                ) as? [String: Any]
                XCTAssertEqual(body?["name"] as? String, "Person")
                XCTAssertEqual(body?["confirm_password"] as? String, "safe-password")
                XCTAssertNil(body?["username"])
                XCTAssertNil(body?["token"])
                return (
                    Self.response(for: request, status: 200),
                    Data(#"{"message":"Check your email"}"#.utf8)
                )
            case ("POST", "/api/auth/requestPasswordReset"):
                XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
                let body = try JSONSerialization.jsonObject(
                    with: Self.bodyData(for: request)
                ) as? [String: Any]
                XCTAssertEqual(body?["email"] as? String, "person@example.com")
                return (
                    Self.response(for: request, status: 200),
                    Data(#"{"message":"Check your email","link":"https://chat.example.com/reset-password?token=secret&userId=user"}"#.utf8)
                )
            case ("POST", "/api/auth/resetPassword"):
                XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
                let body = try JSONSerialization.jsonObject(
                    with: Self.bodyData(for: request)
                ) as? [String: Any]
                XCTAssertEqual(body?["userId"] as? String, "user")
                XCTAssertEqual(body?["token"] as? String, "one-shot")
                return (
                    Self.response(for: request, status: 200),
                    Data(#"{"message":"Password reset was successful"}"#.utf8)
                )
            case ("POST", "/api/user/verify"):
                XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
                return (
                    Self.response(for: request, status: 200),
                    Data(#"{"message":"Email verification was successful","status":"success"}"#.utf8)
                )
            case ("POST", "/api/user/verify/resend"):
                XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
                return (
                    Self.response(for: request, status: 200),
                    Data(#"{"message":"Check your email"}"#.utf8)
                )
            case ("GET", "/api/user/terms"):
                XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer token")
                return (
                    Self.response(for: request, status: 200),
                    Data(#"{"termsAccepted":false,"termsAcceptedAt":null}"#.utf8)
                )
            case ("POST", "/api/user/terms/accept"):
                XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer token")
                return (
                    Self.response(for: request, status: 200),
                    Data(#"{"message":"Terms accepted successfully","termsAcceptedAt":"2026-08-18T10:00:00Z"}"#.utf8)
                )
            default:
                XCTFail("Unexpected account-access request: \(request.httpMethod ?? "nil") \(request.url?.path ?? "nil")")
                return (Self.response(for: request, status: 500), Data())
            }
        }
        let (repository, _) = try await makeRepository()

        let registration = try await repository.register(AccountRegistration(
            name: "Person",
            email: "person@example.com",
            password: "safe-password",
            confirmationPassword: "safe-password"
        ))
        let reset = try await repository.requestPasswordReset(email: "person@example.com")
        let completion = try await repository.completePasswordReset(PasswordResetCompletion(
            userID: "user",
            token: "one-shot",
            password: "new-password"
        ))
        let verification = try await repository.verifyEmail(EmailVerification(
            email: "person@example.com",
            token: "one-shot"
        ))
        let resend = try await repository.resendEmailVerification(email: "person@example.com")
        let status = try await repository.termsAcceptanceStatus()
        let accepted = try await repository.acceptTerms()

        XCTAssertEqual(registration.notice.message, "Check your email")
        XCTAssertEqual(reset.recoveryURL?.scheme, "https")
        XCTAssertEqual(completion.notice.message, "Password reset was successful")
        XCTAssertEqual(verification.notice.status, "success")
        XCTAssertEqual(resend.notice.message, "Check your email")
        XCTAssertFalse(status.accepted)
        XCTAssertTrue(accepted.accepted)
        XCTAssertNotNil(accepted.acceptedAt)
    }
}
