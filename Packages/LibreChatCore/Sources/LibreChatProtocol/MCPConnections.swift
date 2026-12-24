import Foundation
import LibreChatDomain

public struct LibreChatMCPServerDTO: Decodable, Equatable, Sendable {
    public var title: String?
    public var description: String?
    public var type: String?
    public var source: String?
    public var consumeOnly: Bool?
    public var requestScoped: Bool?
    public var requiresOAuth: Bool?
    public var inspectionFailed: Bool?
    public var customUserVars: [String: LibreChatMCPCustomUserVarDTO]?
    /// Set for servers stored in the database; YAML servers have none.
    public var dbId: String?
    public var url: String?
    public var iconPath: String?
    public var apiKey: LibreChatMCPServerAPIKeyDTO?
    public var oauth: LibreChatMCPServerOAuthDTO?
    public var obo: LibreChatMCPServerOBODTO?
    public var support_contact: LibreChatMCPSupportContactDTO?

    public init(
        title: String? = nil,
        description: String? = nil,
        type: String? = nil,
        source: String? = nil,
        consumeOnly: Bool? = nil,
        requiresOAuth: Bool? = nil,
        inspectionFailed: Bool? = nil
    ) {
        self.title = title
        self.description = description
        self.type = type
        self.source = source
        self.consumeOnly = consumeOnly
        self.requiresOAuth = requiresOAuth
        self.inspectionFailed = inspectionFailed
    }
}

/// `/api/mcp/servers` is a top-level dictionary keyed by the server's stable
/// configuration name rather than a conventional list envelope.
public struct LibreChatMCPServersDTO: Decodable, Equatable, Sendable {
    public var servers: [String: LibreChatMCPServerDTO]

    public init(servers: [String: LibreChatMCPServerDTO] = [:]) {
        self.servers = servers
    }

    public init(from decoder: Decoder) throws {
        servers = try decoder.singleValueContainer().decode([String: LibreChatMCPServerDTO].self)
    }
}

public struct LibreChatMCPConnectionStatusDTO: Decodable, Equatable, Sendable {
    public var requiresOAuth: Bool?
    public var connectionState: String?
    public var configurationState: String?
    public var authorizationState: String?

    public init(
        requiresOAuth: Bool? = nil,
        connectionState: String? = nil,
        authorizationState: String? = nil
    ) {
        self.requiresOAuth = requiresOAuth
        self.connectionState = connectionState
        self.authorizationState = authorizationState
    }
}

public struct LibreChatMCPConnectionStatusesDTO: Decodable, Equatable, Sendable {
    public var success: Bool?
    public var connectionStatus: [String: LibreChatMCPConnectionStatusDTO]

    public init(
        success: Bool? = nil,
        connectionStatus: [String: LibreChatMCPConnectionStatusDTO] = [:]
    ) {
        self.success = success
        self.connectionStatus = connectionStatus
    }
}

public enum LibreChatMCPMapper {
    public static func catalog(
        servers: LibreChatMCPServersDTO,
        statuses: LibreChatMCPConnectionStatusesDTO,
        permissions: [String: Int] = [:],
        fetchedAt: Date = Date()
    ) throws -> MCPConnectionCatalog {
        guard statuses.success == true else {
            throw LibreChatProtocolError.invalidResponse
        }

        let connections = servers.servers.compactMap { rawName, server -> MCPConnection? in
            let name = MCPServerName(rawValue: rawName)
            guard name.isValidDisplayIdentity else { return nil }

            let status = statuses.connectionStatus[rawName]
            /// The web falls back to VIEW for servers without a database id.
            let bits = server.dbId.flatMap { permissions[$0] } ?? 1
            let title = normalized(server.title, limit: 200) ?? rawName
            var connection = MCPConnection(
                name: name,
                title: title,
                description: normalized(server.description, limit: 4_000),
                transport: transport(server.type),
                source: source(server.source),
                isAgentOnly: server.consumeOnly == true,
                requiresOAuth: status?.requiresOAuth ?? server.requiresOAuth == true,
                connectionState: connectionState(status?.connectionState),
                authorizationState: authorizationState(status?.authorizationState),
                inspectionFailed: server.inspectionFailed == true,
                customVariables: customVariables(server.customUserVars),
                canEdit: bits & 2 != 0,
                canDelete: bits & 4 != 0,
                resourceID: server.dbId
            )
            let contact = [server.support_contact?.name, server.support_contact?.email]
                .compactMap { normalized($0, limit: 200) }
                .joined(separator: ", ")
            connection.supportContact = contact.isEmpty ? nil : contact
            return connection
        }.sorted {
            let lhs = $0.title.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
            let rhs = $1.title.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
            return lhs == rhs ? $0.name.rawValue < $1.name.rawValue : lhs < rhs
        }

        return MCPConnectionCatalog(connections: connections, fetchedAt: fetchedAt)
    }

    /// Keys the server reserves (`LIBRECHAT_*`) are never user-editable.
    static func customVariables(_ vars: [String: LibreChatMCPCustomUserVarDTO]?) -> [MCPCustomVariable] {
        (vars ?? [:]).compactMap { key, value -> MCPCustomVariable? in
            guard !key.isEmpty, !key.hasPrefix("LIBRECHAT_") else { return nil }
            return MCPCustomVariable(
                key: key,
                title: normalized(value.title, limit: 200) ?? key,
                description: normalized(value.description, limit: 4_000) ?? "",
                isSensitive: value.sensitive != false,
                isOptional: value.optional
            )
        }
        .sorted { $0.key < $1.key }
    }

    /// The web's reading of a reinitialize response (`useMCPServerManager`).
    public static func connectOutcome(_ response: LibreChatMCPReinitializeResponseDTO, serverName: String) -> MCPConnectOutcome {
        let url = response.oauthUrl.flatMap(URL.init(string:)).flatMap { url in
            ["https", "http"].contains(url.scheme?.lowercased() ?? "") ? url : nil
        }
        if response.success != true || (response.oauthRequired == true && url == nil) {
            return .failed(failureMessage(response, serverName: serverName))
        }
        if response.oauthRequired == true, let url { return .authorize(url) }
        if response.connectionDeferred == true { return .deferred }
        return .connected
    }

    static func failureMessage(_ response: LibreChatMCPReinitializeResponseDTO, serverName: String) -> String {
        switch response.failureReason {
        case "unreachable":
            "Connection attempt to the MCP server failed. Make sure the URL, the server type, and any authentication configuration are correct, and that the URL is reachable."
        case "missing_custom_user_vars":
            "MCP server '\(serverName)' requires variables [\((response.missingUserVars ?? []).joined(separator: ", "))] which are not set."
        case "oauth_required":
            "MCP server '\(serverName)' needs authentication. Reconnect to continue; if that fails, revoke its access and try again."
        default:
            "Failed to initialize MCP server."
        }
    }

    private static func normalized(_ value: String?, limit: Int) -> String? {
        guard let value else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.utf16.count <= limit else { return nil }
        return trimmed
    }

    private static func transport(_ value: String?) -> MCPTransportKind {
        switch value?.lowercased() {
        case "streamable-http", "http": .streamableHTTP
        case "sse": .serverSentEvents
        case "websocket": .webSocket
        case "stdio": .localProcess
        case let value?: .unknown(value)
        case nil: .unknown("")
        }
    }

    private static func source(_ value: String?) -> MCPServerSource {
        switch value?.lowercased() {
        case "yaml", "config": .serverConfiguration
        case "plugin": .organization
        case "user": .user
        case let value?: .unknown(value)
        case nil: .unknown("")
        }
    }

    private static func connectionState(_ value: String?) -> MCPConnectionState {
        switch value?.lowercased() {
        case "disconnected": .disconnected
        case "connecting": .connecting
        case "connected": .connected
        case "error": .error
        case let value: .unknown(value)
        }
    }

    private static func authorizationState(_ value: String?) -> MCPAuthorizationState {
        switch value?.lowercased() {
        case "not_required": .notRequired
        case "authorizing": .authorizing
        case "authorized": .authorized
        case "needs_authorization": .needsAuthorization
        case "error": .error
        case let value: .unknown(value)
        }
    }
}

public struct LibreChatMCPCustomUserVarDTO: Decodable, Equatable, Sendable {
    public var title: String?
    public var description: String?
    public var sensitive: Bool?
    public var optional: Bool?
}

public struct LibreChatMCPReinitializeResponseDTO: Decodable, Equatable, Sendable {
    public var success: Bool?
    public var message: String?
    public var oauthRequired: Bool?
    public var oauthUrl: String?
    public var flowId: String?
    public var failureReason: String?
    public var missingUserVars: [String]?
    public var connectionDeferred: Bool?
}

public struct LibreChatMCPAuthValuesDTO: Decodable, Equatable, Sendable {
    public var authValueFlags: [String: Bool]?
    public var authValues: [String: String]?
}

struct LibreChatUserPluginsUpdateDTO: Encodable, Sendable {
    var pluginKey: String
    var action: String
    var auth: [String: String]
}

public enum LibreChatMCPAPI {
    static let pluginPrefix = "mcp_"

    public static func reinitialize(_ name: MCPServerName) -> APIRequest<LibreChatMCPReinitializeResponseDTO> {
        APIRequest(
            method: .post,
            path: "api/mcp/\(name.rawValue)/reinitialize",
            pathComponents: ["api", "mcp", name.rawValue, "reinitialize"],
            retryPolicy: .never
        )
    }

    public static func cancelOAuth(_ name: MCPServerName) -> APIRequest<EmptyResponse> {
        APIRequest(
            method: .post,
            path: "api/mcp/oauth/cancel/\(name.rawValue)",
            pathComponents: ["api", "mcp", "oauth", "cancel", name.rawValue],
            retryPolicy: .never
        )
    }

    public static func authValues(_ name: MCPServerName) -> APIRequest<LibreChatMCPAuthValuesDTO> {
        APIRequest(
            path: "api/mcp/\(name.rawValue)/auth-values",
            pathComponents: ["api", "mcp", name.rawValue, "auth-values"]
        )
    }

    /// `install` stores the non-empty values; `uninstall` with no values is the
    /// web's revoke, which also drops the server's OAuth tokens.
    public static func updateVariables(
        _ name: MCPServerName,
        values: [String: String]?
    ) throws -> APIRequest<EmptyResponse> {
        let auth = (values ?? [:]).filter { key, value in !key.hasPrefix("LIBRECHAT_") && !value.isEmpty }
        return try APIRequest(
            path: "api/user/plugins",
            pathComponents: ["api", "user", "plugins"],
            body: LibreChatUserPluginsUpdateDTO(
                pluginKey: pluginPrefix + name.rawValue,
                action: values == nil ? "uninstall" : "install",
                auth: auth
            )
        )
    }

    public static func servers() -> APIRequest<LibreChatMCPServersDTO> {
        APIRequest(
            method: .get,
            path: "api/mcp/servers",
            authorization: .bearer,
            retryPolicy: .idempotent(maximumAttempts: 2)
        )
    }

    public static func connectionStatuses() -> APIRequest<LibreChatMCPConnectionStatusesDTO> {
        APIRequest(
            method: .get,
            path: "api/mcp/connection/status",
            authorization: .bearer,
            retryPolicy: .idempotent(maximumAttempts: 2)
        )
    }
}
