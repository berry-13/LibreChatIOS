import Foundation
import LibreChatDomain

/// `/api/roles`: what each role may do, edited by administrators.
public enum LibreChatRolePermissionsAPI {
    /// The web edits role permissions only for an ADMIN user.
    public static func isAvailable(role: String?) -> Bool {
        role == RolePermissionRules.adminRole
    }

    public static func role(name: String) -> APIRequest<RolePermissionsSnapshot> {
        APIRequest(path: "api/roles/\(name)", pathComponents: ["api", "roles", name])
    }

    /// Every role an administrator can pick, custom ones included.
    public static func list() -> APIRequest<RoleList> {
        APIRequest(
            path: "api/admin/roles",
            pathComponents: ["api", "admin", "roles"],
            queryItems: [URLQueryItem(name: "limit", value: "200")]
        )
    }

    /// Sends every flag of the type, as the web's form does.
    public static func update(
        role: String,
        section: RolePermissionSection,
        flags: [String: Bool]
    ) throws -> APIRequest<EmptyResponse> {
        try APIRequest(
            method: .put,
            path: "api/roles/\(role)/\(section.path)",
            pathComponents: ["api", "roles", role, section.path],
            body: flags
        )
    }
}
