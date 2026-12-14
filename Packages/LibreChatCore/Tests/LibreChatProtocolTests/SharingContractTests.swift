import Foundation
import LibreChatDomain
import Testing
@testable import LibreChatProtocol

struct SharingContractTests {
    private func principal(_ json: String) throws -> SharePrincipal {
        try JSONDecoder().decode(SharePrincipal.self, from: Data(json.utf8))
    }

    @Test func aSaveSendsOnlyWhatChangedLikeTheWebDialog() throws {
        let owner = try principal(#"{"type":"user","id":"u1","idOnTheSource":"oid-1","name":"Ada","accessRoleId":"agent_owner"}"#)
        let viewer = try principal(#"{"type":"group","id":"g1","name":"Ops","accessRoleId":"agent_viewer","viewInsights":true}"#)
        let removed = try principal(#"{"type":"user","id":"u2","name":"Bo","accessRoleId":"agent_viewer"}"#)
        let current = ResourceShareState(principals: [owner, viewer, removed], isPublic: false, publicRoleID: nil)

        var promoted = viewer
        promoted.accessRoleID = "agent_editor"
        // The same person found again by search carries the local id only.
        let duplicateOwner = try principal(#"{"type":"user","id":"u1","name":"Ada","accessRoleId":"agent_owner"}"#)
        let added = try principal(#"{"type":"role","id":"ADMIN","name":"ADMIN","accessRoleId":"agent_viewer"}"#)
        let draft = ResourceShareState(principals: [owner, promoted, duplicateOwner, added], isPublic: false, publicRoleID: nil)

        let request = try LibreChatSharingAPI.update(.agent, id: "a1", from: current, to: draft)
        let requestBody = try #require(request.body)
        let body = try #require(try JSONSerialization.jsonObject(with: requestBody) as? [String: Any])
        let updated = try #require(body["updated"] as? [[String: Any]])
        #expect(updated.map { $0["id"] as? String } == ["g1", "ADMIN"])
        #expect(updated[0]["accessRoleId"] as? String == "agent_editor")
        #expect(updated[0]["viewInsights"] == nil)
        #expect((body["removed"] as? [[String: Any]])?.map { $0["id"] as? String } == ["u2"])
        #expect(body["public"] == nil)

        let publicDraft = ResourceShareState(principals: current.principals, isPublic: true, publicRoleID: "agent_viewer")
        let publicData = try #require(LibreChatSharingAPI.update(.agent, id: "a1", from: current, to: publicDraft).body)
        let publicBody = try #require(try JSONSerialization.jsonObject(with: publicData) as? [String: Any])
        #expect(publicBody["public"] as? Bool == true)
        #expect(publicBody["publicAccessRoleId"] as? String == "agent_viewer")
    }

    @Test func roleScopesFollowTheShareBitsAndPeoplePickerLookups() throws {
        let role = try JSONDecoder().decode(JSONValue.self, from: Data("""
        {"name":"USER","permissions":{
          "AGENTS":{"SHARE":true,"SHARE_PUBLIC":false},
          "PROMPTS":{"SHARE":true,"SHARE_GROUPS":false,"SHARE_PUBLIC":true},
          "PEOPLE_PICKER":{"VIEW_USERS":true,"VIEW_GROUPS":true,"VIEW_ROLES":false}}}
        """.utf8))
        // Groups inherit SHARE when SHARE_GROUPS is absent; roles still need VIEW_ROLES.
        #expect(ShareScopes(role: role, resourceType: .agent) == ShareScopes(principalTypes: ["user", "group"], everyone: false))
        #expect(ShareScopes(role: role, resourceType: .promptGroup) == ShareScopes(principalTypes: ["user"], everyone: true))
        #expect(!ShareScopes(role: role, resourceType: .skill).canShare)
    }
}
