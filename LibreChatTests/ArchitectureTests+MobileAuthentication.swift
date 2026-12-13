import LibreChatDomain
import LibreChatProtocol
import XCTest
@testable import LibreChat

extension ArchitectureTests {
    func testMobileAuthenticationCallbackRequiresExactOriginPathAndUniqueQueryItems() throws {
        let valid = try XCTUnwrap(URL(string: "librechat://auth/callback?state=expected&code=single-use"))
        XCTAssertEqual(
            try MobileAuthenticationCallbackParser.authorizationCode(
                from: valid,
                expectedState: "expected"
            ),
            "single-use"
        )

        let invalidURLs = [
            "librechat://other/callback?state=expected&code=single-use",
            "librechat://auth/other?state=expected&code=single-use",
            "librechat://auth/callback?state=expected&state=expected&code=single-use",
            "librechat://auth/callback?state=expected&code=one&code=two",
            "librechat://auth/callback?state=expected&code=single-use&profile=other",
            "librechat://auth/callback?state=expected&code=single-use#fragment"
        ]
        for rawValue in invalidURLs {
            let url = try XCTUnwrap(URL(string: rawValue))
            XCTAssertThrowsError(
                try MobileAuthenticationCallbackParser.authorizationCode(
                    from: url,
                    expectedState: "expected"
                ),
                rawValue
            )
        }
    }

    func testMobileAuthenticationCallbackRejectsStateMismatchAndErrorResponse() throws {
        let mismatched = try XCTUnwrap(
            URL(string: "librechat://auth/callback?state=other&code=single-use")
        )
        XCTAssertThrowsError(
            try MobileAuthenticationCallbackParser.authorizationCode(
                from: mismatched,
                expectedState: "expected"
            )
        ) { error in
            guard case MobileAuthenticationError.stateMismatch = error else {
                return XCTFail("Expected a state mismatch, got \(error)")
            }
        }

        let denied = try XCTUnwrap(
            URL(string: "librechat://auth/callback?state=expected&error=access_denied")
        )
        XCTAssertThrowsError(
            try MobileAuthenticationCallbackParser.authorizationCode(
                from: denied,
                expectedState: "expected"
            )
        )

        let injectedDescription = try XCTUnwrap(
            URL(string: "librechat://auth/callback?state=expected&code=single-use&error_description=ignored")
        )
        XCTAssertThrowsError(
            try MobileAuthenticationCallbackParser.authorizationCode(
                from: injectedDescription,
                expectedState: "expected"
            )
        )
    }

    func testMobileAuthenticationEndpointStaysOnSelectedServerOriginAndBasePath() throws {
        let baseURL = try XCTUnwrap(URL(string: "https://chat.example.com/librechat"))
        XCTAssertEqual(
            try MobileAuthenticationCoordinator.endpoint(
                "https://chat.example.com/librechat/api/auth/mobile/authorize",
                fallback: "unused",
                baseURL: baseURL
            ).path,
            "/librechat/api/auth/mobile/authorize"
        )
        XCTAssertEqual(
            try MobileAuthenticationCoordinator.endpoint(
                nil,
                fallback: "api/auth/mobile/authorize",
                baseURL: baseURL
            ).path,
            "/librechat/api/auth/mobile/authorize"
        )

        for rawValue in [
            "http://chat.example.com/librechat/api/auth/mobile/authorize",
            "https://other.example.com/librechat/api/auth/mobile/authorize",
            "https://chat.example.com/api/auth/mobile/authorize",
            "https://chat.example.com/librechat/%2e%2e/authorize"
        ] {
            XCTAssertThrowsError(
                try MobileAuthenticationCoordinator.endpoint(
                    rawValue,
                    fallback: "unused",
                    baseURL: baseURL
                ),
                rawValue
            )
        }
    }

    func testMobileAuthenticationFailsWhenSecureRandomGenerationFails() {
        XCTAssertThrowsError(
            try MobileAuthenticationCoordinator.randomURLSafeValue(
                byteCount: 32,
                randomBytes: { _ in throw MobileAuthenticationError.invalidConfiguration }
            )
        )
    }
}
