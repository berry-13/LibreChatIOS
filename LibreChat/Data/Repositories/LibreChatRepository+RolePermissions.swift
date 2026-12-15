import Foundation
import LibreChatDomain
import LibreChatProtocol

extension LibreChatRepository {
    func rolePermissions(role: String) async throws -> RolePermissionsSnapshot {
        _ = try activeAccountID()
        return try await runtime.restClient.send(LibreChatRolePermissionsAPI.role(name: role))
    }

    /// The roles to pick from; the system roles when the list is unreadable or empty.
    func editableRoleNames() async -> [String] {
        guard (try? activeAccountID()) != nil,
              let list = try? await runtime.restClient.send(LibreChatRolePermissionsAPI.list()),
              !list.roles.isEmpty else { return RolePermissionRules.systemRoles }
        return list.roles.map(\.name)
    }

    func updateRolePermissions(role: String, section: RolePermissionSection, flags: [String: Bool]) async throws {
        _ = try activeAccountID()
        _ = try await runtime.restClient.send(LibreChatRolePermissionsAPI.update(role: role, section: section, flags: flags))
    }
}
