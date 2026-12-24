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

extension AgentAPIKeysContractTests {
    private func grant(revision: String? = nil) throws -> KeyMCPGrant {
        let data = Data(#"""
        {
          "state":"changed","targets":[{
            "resource":{"serverName":"docs","url":"https://example.org","credentialMode":"anonymous","scopes":[]},
            "permittedTools":[{"tools":["sys__all__sys","read"]},{"tools":["read","write"]}]
          }],
          "allowed":{"docs":["sys__all__sys"]},"changed":{"docs":["write"]},
          "offer":{"digest":"offer","maxLifetimeHours":3}
        }
        """#.utf8)
        var object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        object["revision"] = revision
        return try JSONDecoder().decode(KeyMCPGrant.self, from: JSONSerialization.data(withJSONObject: object))
    }

    @Test func changedToolsRequireANewChoiceEvenWithWholeServerAccess() throws {
        var draft = KeyGrantDraft(grant: try grant(revision: "r1"))
        #expect(draft.allowed["docs"] == Set(["read"]))
        draft.set(KeyGrantDraft.allTools, on: "docs", enabled: true)
        #expect(draft.allowed["docs"] == Set(["read", "write", KeyGrantDraft.allTools]))
        draft.set("write", on: "docs", enabled: false)
        #expect(draft.allowed["docs"] == Set(["read"]))
        draft.set("read", on: "docs", enabled: false)
        #expect(!draft.canConfirm)
        draft.set("write", on: "docs", enabled: true)
        draft.hours = 4
        #expect(!draft.canConfirm)
        draft.hours = 3
        #expect(draft.canConfirm)
    }

    @Test func grantWritesBindToTheOfferAndStoredRevisionWithoutRetries() throws {
        let api = LibreChatAgentAPIKeysAPI.self
        #expect(api.grantAgents().path == "api/api-keys/agents")
        let path = "api/api-keys/k1/agents/agent_a/mcp-consent"
        let read = try api.grant(keyID: "k1", agentID: "agent_a")
        #expect(read.path == path)
        let draft = KeyGrantDraft(grant: try grant())
        let create = try api.confirmGrant(keyID: "k1", agentID: "agent_a", draft: draft)
        #expect(create.method == .post)
        #expect(create.path == path)
        #expect(create.retryPolicy == .never)
        let data = try #require(create.body)
        let body = try JSONDecoder().decode([String: JSONValue].self, from: data)
        #expect(body["expectedRevision"] == .null)
        #expect(body["offerDigest"] == .string("offer"))
        #expect(body["allow"] == .object(["docs": .array([.string("read")])]))
        #expect(body["lifetimeHours"] == .number(1))
        let revoke = try api.revokeGrant(keyID: "k1", agentID: "agent_a", grant: grant(revision: "r1"))
        #expect(revoke.method == .delete)
        #expect(revoke.path == path)
        #expect(revoke.retryPolicy == .never)
        let bytes = try #require(revoke.body)
        let payload = try JSONDecoder().decode([String: String].self, from: bytes)
        #expect(payload == ["expectedRevision": "r1"])
    }

    @Test func ownChatsKeysSayTheirLimit() throws {
        var draft = AgentAPIKeyDraft(name: "CI")
        draft.ownChatsOnly = true
        let request = try LibreChatAgentAPIKeysAPI.create(draft)
        let body = try #require(request.body.flatMap { String(data: $0, encoding: .utf8) })
        #expect(body.contains(#""ownChatsOnly":true"#))
        let list = try JSONDecoder().decode(AgentAPIKeyListDTO.self, from: Data(
            #"{"keys":[{"id":"k1","name":"CI","keyPrefix":"sk-lc-se","ownChatsOnly":true}]}"#.utf8
        ))
        #expect(list.domainModel().first?.ownChatsOnly == true)
    }
}
