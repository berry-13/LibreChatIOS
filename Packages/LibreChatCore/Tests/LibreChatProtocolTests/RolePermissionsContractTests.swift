import Foundation
import LibreChatDomain
import Testing
@testable import LibreChatProtocol

/// The web's Admin Settings rules: share scopes, lookup conflicts, defaults
/// for a role that lacks a type, and the ADMIN lockout guard.
struct RolePermissionsContractTests {
    @Test func adminSettingsRulesMatchTheWeb() throws {
        let json = #"{"name": "EDITORS", "permissions": {"PROMPTS": {"USE": true, "SHARE": true, "note": "x"}, "PEOPLE_PICKER": {"VIEW_USERS": true}}}"#
        let role = try JSONDecoder().decode(RolePermissionsSnapshot.self, from: Data(json.utf8))
        let prompts = role.flags(for: "PROMPTS")
        #expect(prompts == ["USE": true, "SHARE": true])
        // A role stored before SHARE_GROUPS existed inherits it from SHARE.
        let form = RolePermissionRules.formValues(prompts, section: .prompts)
        #expect(form["SHARE_GROUPS"] == true && form["SHARE_PUBLIC"] == false)
        // Groups need VIEW_GROUPS and VIEW_ROLES, which this role lacks.
        #expect(ShareScope.conflicts(prompts, picker: role.flags(for: "PEOPLE_PICKER")) == [.groups])
        // A custom role without the type falls back to the USER defaults.
        #expect(role.flags(for: "MARKETPLACE") == ["USE": false])

        #expect(RolePermissionRules.revokesAdminUse(role: "ADMIN", section: .agents, original: ["USE": true], edited: ["USE": false]))
        #expect(!RolePermissionRules.revokesAdminUse(role: "USER", section: .agents, original: ["USE": true], edited: ["USE": false]))
    }
}
