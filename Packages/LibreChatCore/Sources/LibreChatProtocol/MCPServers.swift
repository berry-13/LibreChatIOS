import Foundation
import LibreChatDomain

public struct LibreChatMCPServerAPIKeyDTO: Codable, Equatable, Sendable {
    public var source: String?
    public var authorization_type: String?
    public var key: String?
    public var custom_header: String?
}

public struct LibreChatMCPServerOAuthDTO: Codable, Equatable, Sendable {
    public var client_id: String?
    public var client_secret: String?
    public var authorization_url: String?
    public var token_url: String?
    public var scope: String?
    public var token_exchange_method: String?
    public var redirect_uri: String?
    public var grant_types_supported: [String]?
    public var token_endpoint_auth_methods_supported: [String]?
    public var response_types_supported: [String]?
    public var code_challenge_methods_supported: [String]?
}

public struct LibreChatMCPServerOBODTO: Codable, Equatable, Sendable {
    public var scopes: String?
}

public struct LibreChatMCPSupportContactDTO: Codable, Equatable, Sendable {
    public var name: String?
    public var email: String?
}

/// The `config` the web's MCP server form submits (`useMCPServerForm`).
struct LibreChatMCPServerConfigDTO: Encodable, Equatable, Sendable {
    var type: String
    var url: String
    var title: String
    var description: String?
    var iconPath: String?
    var oauth: LibreChatMCPServerOAuthDTO?
    var apiKey: LibreChatMCPServerAPIKeyDTO?
    var obo: LibreChatMCPServerOBODTO?
    var support_contact: LibreChatMCPSupportContactDTO?
}

struct LibreChatMCPServerWriteDTO: Encodable, Sendable {
    var config: LibreChatMCPServerConfigDTO
}

public struct LibreChatMCPServerCreatedDTO: Decodable, Equatable, Sendable {
    public var serverName: String
}

public enum LibreChatMCPServerForm {
    static func config(_ draft: MCPServerDraft) -> LibreChatMCPServerConfigDTO {
        var config = LibreChatMCPServerConfigDTO(
            type: draft.transport.rawValue,
            url: draft.normalizedURL,
            title: draft.title.trimmingCharacters(in: .whitespaces),
            description: nonEmpty(draft.description),
            iconPath: nonEmpty(draft.iconPath)
        )
        // The update replaces the whole definition, so a contact left out is erased.
        let contact = LibreChatMCPSupportContactDTO(
            name: nonEmpty(draft.supportName), email: nonEmpty(draft.supportEmail)
        )
        config.support_contact = contact == LibreChatMCPSupportContactDTO() ? nil : contact
        switch draft.authKind {
        case .none:
            break
        case .apiKey:
            config.apiKey = LibreChatMCPServerAPIKeyDTO(
                source: draft.keySource.rawValue,
                authorization_type: draft.keyAuthorization.rawValue,
                key: draft.keySource == .admin ? nonEmpty(draft.apiKey) : nil,
                custom_header: draft.keyAuthorization == .custom ? nonEmpty(draft.customHeader) : nil
            )
        case .oauth:
            let oauth = LibreChatMCPServerOAuthDTO(
                client_id: nonEmpty(draft.oauthClientID),
                client_secret: nonEmpty(draft.oauthClientSecret),
                authorization_url: nonEmpty(draft.oauthAuthorizationURL),
                token_url: nonEmpty(draft.oauthTokenURL),
                scope: nonEmpty(draft.oauthScope),
                token_exchange_method: draft.tokenExchange?.rawValue,
                redirect_uri: nonEmpty(draft.oauthRedirectURI),
                grant_types_supported: draft.oauthSupportedLists["grant_types_supported"],
                token_endpoint_auth_methods_supported: draft.oauthSupportedLists["token_endpoint_auth_methods_supported"],
                response_types_supported: draft.oauthSupportedLists["response_types_supported"],
                code_challenge_methods_supported: draft.oauthSupportedLists["code_challenge_methods_supported"]
            )
            config.oauth = oauth == LibreChatMCPServerOAuthDTO() ? nil : oauth
        case .onBehalfOf:
            config.obo = nonEmpty(draft.oboScopes).map { LibreChatMCPServerOBODTO(scopes: $0) }
        }
        return config
    }

    /// The edit form's starting values: secrets are never prefilled.
    public static func draft(_ server: LibreChatMCPServerDTO) -> MCPServerDraft {
        var draft = MCPServerDraft()
        draft.title = server.title ?? ""
        draft.description = server.description ?? ""
        draft.iconPath = server.iconPath ?? ""
        draft.url = server.url ?? ""
        draft.supportName = server.support_contact?.name ?? ""
        draft.supportEmail = server.support_contact?.email ?? ""
        draft.transport = server.type == "sse" ? .serverSentEvents : .streamableHTTP
        if let obo = server.obo {
            draft.authKind = .onBehalfOf
            draft.oboScopes = obo.scopes ?? ""
        } else if server.oauth != nil {
            draft.authKind = .oauth
        } else if server.apiKey != nil {
            draft.authKind = .apiKey
        }
        if let apiKey = server.apiKey {
            draft.keySource = apiKey.source == "user" ? .user : .admin
            draft.keyAuthorization = apiKey.authorization_type
                .flatMap(MCPServerDraft.KeyAuthorization.init(rawValue:)) ?? .bearer
            draft.customHeader = apiKey.custom_header ?? ""
        }
        if let oauth = server.oauth {
            draft.oauthClientID = oauth.client_id ?? ""
            draft.oauthAuthorizationURL = oauth.authorization_url ?? ""
            draft.oauthTokenURL = oauth.token_url ?? ""
            draft.oauthScope = oauth.scope ?? ""
            draft.tokenExchange = oauth.token_exchange_method.flatMap(MCPServerDraft.TokenExchange.init(rawValue:))
            draft.oauthRedirectURI = oauth.redirect_uri ?? ""
            draft.oauthSupportedLists = [
                "grant_types_supported": oauth.grant_types_supported,
                "token_endpoint_auth_methods_supported": oauth.token_endpoint_auth_methods_supported,
                "response_types_supported": oauth.response_types_supported,
                "code_challenge_methods_supported": oauth.code_challenge_methods_supported,
            ].compactMapValues { $0 }
        }
        return draft
    }

    /// The web's `getMCPServerErrorMessage`. The client keeps the body's
    /// `message`, so the server's codes are recognized from it.
    public static func errorMessage(_ error: Error) -> String? {
        guard case let LibreChatProtocolError.httpStatus(status, message, _) = error,
              let message else { return nil }
        if message.contains("MCP_API_KEY_REENTRY_REQUIRED") || message.hasPrefix("Re-enter apiKey.key") {
            return "Connection settings changed. Re-enter the API key to save this MCP server."
        }
        if message.contains("MCP_OAUTH_SECRET_REENTRY_REQUIRED") || message.hasPrefix("Re-enter oauth.client_secret") {
            return "OAuth settings changed. Re-enter the client secret to save this MCP server."
        }
        if message.contains("MCP_INSPECTION_FAILED") || message.hasPrefix("Failed to connect to MCP server") {
            return "Connection attempt to the provided MCP server failed. Please make sure the URL, the server type, and any authentication configuration are correct, then try again. Also ensure the URL is reachable."
        }
        if message.contains("MCP_DOMAIN_NOT_ALLOWED") || (status == 403 && message.hasPrefix("Domain \"")) {
            return "The MCP server domain is not in the allowed domains list. Please contact your administrator."
        }
        return nil
    }

    private static func nonEmpty(_ value: String) -> String? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}

public extension LibreChatMCPAPI {
    static func server(_ name: MCPServerName) -> APIRequest<LibreChatMCPServerDTO> {
        APIRequest(
            path: "api/mcp/servers/\(name.rawValue)",
            pathComponents: ["api", "mcp", "servers", name.rawValue]
        )
    }

    static func createServer(_ draft: MCPServerDraft) throws -> APIRequest<LibreChatMCPServerCreatedDTO> {
        try APIRequest(
            path: "api/mcp/servers",
            pathComponents: ["api", "mcp", "servers"],
            body: LibreChatMCPServerWriteDTO(config: LibreChatMCPServerForm.config(draft))
        )
    }

    static func updateServer(_ name: MCPServerName, draft: MCPServerDraft) throws -> APIRequest<EmptyResponse> {
        try APIRequest(
            method: .patch,
            path: "api/mcp/servers/\(name.rawValue)",
            pathComponents: ["api", "mcp", "servers", name.rawValue],
            body: LibreChatMCPServerWriteDTO(config: LibreChatMCPServerForm.config(draft))
        )
    }

    static func deleteServer(_ name: MCPServerName) -> APIRequest<EmptyResponse> {
        APIRequest(
            method: .delete,
            path: "api/mcp/servers/\(name.rawValue)",
            pathComponents: ["api", "mcp", "servers", name.rawValue],
            retryPolicy: .never
        )
    }

    /// Permission bits by database id (VIEW 1, EDIT 2, DELETE 4, SHARE 8).
    static func serverPermissions() -> APIRequest<[String: Int]> {
        APIRequest(path: "api/permissions/mcpServer/effective/all")
    }
}
