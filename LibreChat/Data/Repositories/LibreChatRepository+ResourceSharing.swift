import Foundation
import LibreChatDomain
import LibreChatProtocol

extension LibreChatRepository {
    /// Read from the live role, so a scope removed by an admin applies at once.
    func shareScopes(for type: ShareableResourceType) async throws -> ShareScopes {
        let account = try activeAccountID()
        let context = setupContext
        guard let roleName = activeUserRole?.trimmingCharacters(in: .whitespacesAndNewlines), !roleName.isEmpty else {
            return ShareScopes(principalTypes: [], everyone: false)
        }
        let role = try await runtime.restClient.send(APIRequest<JSONValue>(
            path: "api/roles/\(roleName)",
            pathComponents: ["api", "roles", roleName]
        ))
        if type == .eventConnection {
            guard let context, account == accountID else { throw CancellationError() }
            let access = try await setupRead(EventSetup.access, context)
            guard access.canList else { throw LibreChatProtocolError.invalidResponse }
            return ShareScopes(role: role, resourceType: type, eventManager: access.manage)
        }
        return ShareScopes(role: role, resourceType: type)
    }

    /// The web's share gate: the role may share this resource type and the
    /// caller holds the SHARE bit on this resource.
    func canShareResource(_ type: ShareableResourceType, id: String) async -> Bool {
        guard let scopes = try? await shareScopes(for: type), scopes.canShare,
              let permissions = try? await runtime.restClient.send(LibreChatSharingAPI.effectivePermissions(type, id: id))
        else { return false }
        return (permissions.permissionBits ?? 0) & 8 != 0
    }

    func shareState(_ type: ShareableResourceType, id: String) async throws -> ResourceShareState {
        _ = try activeAccountID()
        return try await runtime.restClient.send(LibreChatSharingAPI.state(type, id: id)).state
    }

    func shareRoles(_ type: ShareableResourceType) async throws -> [ShareAccessRole] {
        _ = try activeAccountID()
        return try await runtime.restClient.send(LibreChatSharingAPI.roles(type))
    }

    func searchPrincipals(_ query: String, types: [String]) async throws -> [SharePrincipal] {
        _ = try activeAccountID()
        return try await runtime.restClient.send(LibreChatSharingAPI.search(query, types: types)).results
    }

    func updateSharing(
        _ type: ShareableResourceType,
        id: String,
        from current: ResourceShareState,
        to draft: ResourceShareState
    ) async throws {
        _ = try activeAccountID()
        _ = try await runtime.restClient.send(LibreChatSharingAPI.update(type, id: id, from: current, to: draft))
    }
}
