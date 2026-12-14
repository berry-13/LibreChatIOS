import Foundation
import LibreChatDomain
import LibreChatProtocol

extension LibreChatRepository {
    func mcpConnections() async throws -> MCPConnectionCatalog {
        _ = try activeAccountID()
        async let servers = runtime.restClient.send(LibreChatMCPAPI.servers())
        async let statuses = runtime.restClient.send(LibreChatMCPAPI.connectionStatuses())
        return try await LibreChatMCPMapper.catalog(
            servers: servers,
            statuses: statuses
        )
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

    func mcpVariableFlags(_ name: MCPServerName) async throws -> [String: Bool] {
        _ = try activeAccountID()
        return try await runtime.restClient.send(LibreChatMCPAPI.authValues(name)).authValueFlags ?? [:]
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
