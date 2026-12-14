import Foundation
import LibreChatDomain
import Testing
@testable import LibreChatProtocol

/// Display name and email changes on LibreChat dev 65c6a93.
struct AccountChangesContractTests {
    @Test func nameAndEmailRequestsMatchTheServerRoutes() throws {
        let rename = try LibreChatAccountProfileAPI.updateName("  Ada O’Brien-Lovelace ")
        #expect(rename.method == .patch)
        #expect(rename.path == "api/user/name")
        #expect(try body(rename.body) == ["name": "Ada O’Brien-Lovelace"])
        #expect(throws: LibreChatProtocolError.self) { try LibreChatAccountProfileAPI.updateName("<script>") }
        #expect(DisplayName.normalized(String(repeating: "a", count: 81)) == nil)
        // The server counts UTF-16 units: 41 accented letters are 82 of them.
        #expect(DisplayName.normalized(String(repeating: "e\u{0301}", count: 41)) == nil)

        let email = try LibreChatAccountProfileAPI.requestEmailChange(newEmail: " new@example.com ", currentPassword: "pw")
        #expect(email.method == .post)
        #expect(email.path == "api/user/email/change")
        #expect(try body(email.body) == ["newEmail": "new@example.com", "currentPassword": "pw"])
    }

    @Test func authenticatedConfigGatesNameAndEmailChanges() throws {
        let config = #"{"emailEnabled":true,"allowEmailChange":true}"#
        let startup = try JSONDecoder().decode(StartupConfigDTO.self, from: Data(config.utf8))
        let capabilities = CapabilityDetector().detect(startup: startup, authenticated: true).capabilities
        // An absent nameChange block defaults to enabled, as nameChangeEnabled() does.
        #expect(capabilities.supportsNameChange == true)
        #expect(capabilities.supportsEmailChange == true)

        let anonymous = CapabilityDetector().detect(startup: startup).capabilities
        #expect(anonymous.supportsNameChange == nil)

        let user = try JSONDecoder().decode(LibreChatUserDTO.self, from: Data(#"{"_id":"u","provider":"local"}"#.utf8))
        #expect(try user.domainModel().provider == "local")
    }

    private func body(_ data: Data?) throws -> [String: String] {
        try JSONDecoder().decode([String: String].self, from: try #require(data))
    }
}
