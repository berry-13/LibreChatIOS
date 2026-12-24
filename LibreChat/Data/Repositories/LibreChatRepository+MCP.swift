import Foundation
import LibreChatDomain
import LibreChatProtocol

extension LibreChatRepository {
    func mcpConnections() async throws -> MCPConnectionCatalog {
        _ = try activeAccountID()
        async let servers = runtime.restClient.send(LibreChatMCPAPI.servers())
        async let statuses = runtime.restClient.send(LibreChatMCPAPI.connectionStatuses())
        /// Without the map every server reads as view-only, as on the web.
        async let permissions = try? runtime.restClient.send(LibreChatMCPAPI.serverPermissions())
        var catalog = try await LibreChatMCPMapper.catalog(
            servers: servers,
            statuses: statuses,
            permissions: permissions ?? [:]
        )
        if !offersMCPContacts {
            for index in catalog.connections.indices {
                catalog.connections[index].supportContact = nil
            }
        }
        return catalog
    }

    /// Off unless the server's `interface.mcpServers.contacts` turns it on.
    var offersMCPContacts: Bool {
        startupConfiguration?.interface?["mcpServers"]?.objectValue?["contacts"]?.boolValue == true
    }

    func mcpServerDraft(_ name: MCPServerName) async throws -> MCPServerDraft {
        _ = try activeAccountID()
        return try await LibreChatMCPServerForm.draft(runtime.restClient.send(LibreChatMCPAPI.server(name)))
    }

    func createMCPServer(_ draft: MCPServerDraft) async throws -> MCPServerName {
        _ = try activeAccountID()
        let created = try await runtime.restClient.send(LibreChatMCPAPI.createServer(draft))
        return MCPServerName(rawValue: created.serverName)
    }

    func updateMCPServer(_ name: MCPServerName, draft: MCPServerDraft) async throws {
        _ = try activeAccountID()
        _ = try await runtime.restClient.send(LibreChatMCPAPI.updateServer(name, draft: draft))
    }

    func deleteMCPServer(_ name: MCPServerName) async throws {
        _ = try activeAccountID()
        _ = try await runtime.restClient.send(LibreChatMCPAPI.deleteServer(name))
    }

    func connectMCP(_ name: MCPServerName) async throws -> MCPConnectOutcome {
        _ = try activeAccountID()
        let response = try await runtime.restClient.send(LibreChatMCPAPI.reinitialize(name))
        return LibreChatMCPMapper.connectOutcome(response, serverName: name.rawValue)
    }

    func cancelMCPAuthorization(_ name: MCPServerName) async throws {
        _ = try activeAccountID()
        _ = try await runtime.restClient.send(LibreChatMCPAPI.cancelOAuth(name))
    }

    func mcpSavedVariables(_ name: MCPServerName) async throws -> MCPSavedVariables {
        _ = try activeAccountID()
        let saved = try await runtime.restClient.send(LibreChatMCPAPI.authValues(name))
        return MCPSavedVariables(flags: saved.authValueFlags ?? [:], values: saved.authValues ?? [:])
    }

    func saveMCPVariables(_ name: MCPServerName, values: [String: String]) async throws {
        _ = try activeAccountID()
        _ = try await runtime.restClient.send(LibreChatMCPAPI.updateVariables(name, values: values))
    }

    func revokeMCP(_ name: MCPServerName) async throws {
        _ = try activeAccountID()
        _ = try await runtime.restClient.send(LibreChatMCPAPI.updateVariables(name, values: nil))
    }
}

/// Supplies the cookies an MCP OAuth callback checks. Reinitialize sets them on
/// the app's own jar; the provider redirect then lands in a web view that has
/// none, so the `oauth_*` binding cookies are copied over. The refresh-token
/// cookie never is, so the web view cannot rotate the app's session.
protocol MCPAuthorizationCookieSource: Sendable {
    func mcpAuthorizationCookies() async -> [StoredCookie]
    var mcpAuthorizationOrigin: URL { get async }
}

extension LibreChatRepository: MCPAuthorizationCookieSource {
    func mcpAuthorizationCookies() async -> [StoredCookie] {
        let host = profile.baseURL.host()?.lowercased() ?? ""
        return await runtime.cookieJar.snapshot().filter { cookie in
            let domain = cookie.domain.trimmingCharacters(in: CharacterSet(charactersIn: ".")).lowercased()
            return cookie.name.hasPrefix("oauth_")
                && !domain.isEmpty
                && (host == domain || host.hasSuffix("." + domain))
        }
    }

    var mcpAuthorizationOrigin: URL {
        get async { profile.baseURL }
    }
}
