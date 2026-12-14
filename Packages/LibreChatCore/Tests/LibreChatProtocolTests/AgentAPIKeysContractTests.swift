import Foundation
import LibreChatDomain
import Testing
@testable import LibreChatProtocol

/// `/api/api-keys` as LibreChat dev 65c6a93 serves it.
struct AgentAPIKeysContractTests {
    @Test func createSendsTheWebPayloadAndRevealsTheSecretOnce() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let request = try LibreChatAgentAPIKeysAPI.create(
            AgentAPIKeyDraft(name: "  CI  ", expiresInDays: nil, requiresReadyMCPServers: true),
            now: now
        )
        #expect(request.method == .post)
        #expect(request.path == "api/api-keys")
        let data = try #require(request.body)
        let body = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(body["name"] as? String == "CI")
        #expect(body["expiresAt"] is NSNull)
        #expect(body["mcpStrict"] as? Bool == true)

        let response = #"""
        {"id":"k1","name":"CI","key":"sk-lc-secret","keyPrefix":"sk-lc-se","createdAt":"2027-01-15T08:00:00.000Z"}
        """#
        let created = try JSONDecoder().decode(AgentAPIKeyDTO.self, from: Data(response.utf8)).createdKey()
        #expect(created.secret == "sk-lc-secret")
        #expect(created.key.expiresAt == nil)

        let list = #"{"keys":[{"id":"k1","name":"CI","keyPrefix":"sk-lc-se","createdAt":"2027-01-15T08:00:00.000Z","lastUsedAt":"2027-01-16T08:00:00.000Z"}],"grants":true}"#
        let keys = try JSONDecoder().decode(AgentAPIKeyListDTO.self, from: Data(list.utf8)).domainModel()
        #expect(keys.map(\.id) == ["k1"])
        #expect(keys.first?.lastUsedAt != nil)

        #expect(LibreChatAgentAPIKeysAPI.delete(id: "k1").pathComponents == ["api", "api-keys", "k1"])
    }

    @Test func remoteAgentsPermissionGatesKeys() throws {
        let role = try JSONDecoder().decode(
            LibreChatRoleDTO.self,
            from: Data(#"{"name":"USER","permissions":{"REMOTE_AGENTS":{"USE":true}}}"#.utf8)
        )
        #expect(LibreChatRoleCapabilityMapper.applying(role, to: ServerCapabilities()).canUseAgentAPIKeys == true)
        let legacy = LibreChatRoleDTO(name: "USER", permissions: LibreChatRolePermissionsDTO())
        #expect(LibreChatRoleCapabilityMapper.applying(legacy, to: ServerCapabilities()).canUseAgentAPIKeys == false)
    }
}
