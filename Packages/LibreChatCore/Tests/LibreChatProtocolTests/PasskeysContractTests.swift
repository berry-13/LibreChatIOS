import Foundation
import LibreChatDomain
import Testing
@testable import LibreChatProtocol

/// Passkey management on LibreChat dev 65c6a93.
struct PasskeysContractTests {
    @Test func managementRequestsMatchTheServerRoutes() throws {
        let list = #"{"passkeys":[{"id":"p/1","name":"iPhone","deviceType":"multiDevice","backedUp":true,"transports":["internal"],"createdAt":"2026-12-01T10:00:00.000Z","lastUsedAt":null}]}"#
        let passkeys = try JSONDecoder().decode(PasskeyListDTO.self, from: Data(list.utf8)).passkeys.map { $0.domainModel() }
        #expect(passkeys.first?.name == "iPhone")
        #expect(passkeys.first?.backedUp == true)
        #expect(passkeys.first?.lastUsedAt == nil)

        let rename = try LibreChatPasskeysAPI.rename(id: "p/1", to: " Work laptop ")
        #expect(rename.method == .patch)
        #expect(rename.pathComponents == ["api", "auth", "passkey", "p/1"])
        #expect(try JSONDecoder().decode([String: String].self, from: #require(rename.body)) == ["name": "Work laptop"])

        let remove = try LibreChatPasskeysAPI.remove(id: "p/1", password: "secret")
        #expect(remove.method == .delete)
        #expect(try JSONDecoder().decode([String: String].self, from: #require(remove.body)) == ["password": "secret"])
    }

    @Test func passkeySupportComesFromThePublicConfig() throws {
        let startup = try JSONDecoder().decode(StartupConfigDTO.self, from: Data(#"{"passkeyLoginEnabled":true}"#.utf8))
        #expect(CapabilityDetector().detect(startup: startup).capabilities.supportsPasskeys == true)
    }
}
