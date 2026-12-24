import Foundation

public struct MCPPermissions: Codable, Equatable, Sendable {
    public var use: Bool
    public var create: Bool
    public var share: Bool
    public var sharePublicly: Bool
    public var configureOnBehalfOf: Bool

    public init(
        use: Bool = false,
        create: Bool = false,
        share: Bool = false,
        sharePublicly: Bool = false,
        configureOnBehalfOf: Bool = false
    ) {
        self.use = use
        self.create = create
        self.share = share
        self.sharePublicly = sharePublicly
        self.configureOnBehalfOf = configureOnBehalfOf
    }
}

public struct MCPServerName: RawRepresentable, Codable, Hashable, Sendable {
    public let rawValue: String

    public init(rawValue: String) {
        self.rawValue = rawValue
    }

    public var isValidDisplayIdentity: Bool {
        let trimmed = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed == rawValue
            && !rawValue.isEmpty
            && rawValue.utf16.count <= 512
            && rawValue.unicodeScalars.allSatisfy { !CharacterSet.controlCharacters.contains($0) }
    }
}

public enum MCPTransportKind: Codable, Equatable, Sendable {
    case streamableHTTP
    case serverSentEvents
    case webSocket
    case localProcess
    case unknown(String)

    public var displayName: String {
        switch self {
        case .streamableHTTP: "Streamable HTTP"
        case .serverSentEvents: "Server-sent events"
        case .webSocket: "WebSocket"
        case .localProcess: "Server-hosted process"
        case .unknown: "Other"
        }
    }
}

public enum MCPServerSource: Codable, Equatable, Sendable {
    case serverConfiguration
    case organization
    case user
    case unknown(String)

    public var displayName: String {
        switch self {
        case .serverConfiguration: "Server managed"
        case .organization: "Organization managed"
        case .user: "User managed"
        case .unknown: "Managed by LibreChat"
        }
    }
}

public enum MCPConnectionState: Codable, Equatable, Sendable {
    case disconnected
    case connecting
    case connected
    case error
    case unknown(String?)

    public var displayName: String {
        switch self {
        case .disconnected: "Disconnected"
        case .connecting: "Connecting"
        case .connected: "Connected"
        case .error: "Connection issue"
        case .unknown: "Status unavailable"
        }
    }
}

public enum MCPAuthorizationState: Codable, Equatable, Sendable {
    case notRequired
    case authorizing
    case authorized
    case needsAuthorization
    case error
    case unknown(String?)

    public var displayName: String {
        switch self {
        case .notRequired: "No sign-in required"
        case .authorizing: "Sign-in in progress"
        case .authorized: "Authorized"
        case .needsAuthorization: "Sign-in required"
        case .error: "Authorization issue"
        case .unknown: "Authorization unknown"
        }
    }
}

public struct MCPConnection: Identifiable, Codable, Equatable, Sendable {
    public var id: MCPServerName { name }

    public let name: MCPServerName
    public var title: String
    public var description: String?
    public var transport: MCPTransportKind
    public var source: MCPServerSource
    public var isAgentOnly: Bool
    public var requiresOAuth: Bool
    public var connectionState: MCPConnectionState
    public var authorizationState: MCPAuthorizationState
    public var inspectionFailed: Bool
    /// Values each user supplies for this server (API keys, usernames).
    public var customVariables: [MCPCustomVariable] = []
    /// Who to ask about this server, when the deployment shows contacts.
    public var supportContact: String?
    /// The EDIT bit on a database-stored server. The web also requires the
    /// role's MCP create permission before offering Edit.
    public var canEdit: Bool = false
    /// The DELETE bit on a database-stored server; same role gate.
    public var canDelete: Bool = false
    /// The database id sharing is keyed on; nil for configuration servers.
    public var resourceID: String?

    public init(
        name: MCPServerName,
        title: String,
        description: String? = nil,
        transport: MCPTransportKind,
        source: MCPServerSource,
        isAgentOnly: Bool = false,
        requiresOAuth: Bool = false,
        connectionState: MCPConnectionState = .unknown(nil),
        authorizationState: MCPAuthorizationState = .unknown(nil),
        inspectionFailed: Bool = false,
        customVariables: [MCPCustomVariable] = [],
        canEdit: Bool = false,
        canDelete: Bool = false,
        resourceID: String? = nil
    ) {
        self.resourceID = resourceID
        self.customVariables = customVariables
        self.canEdit = canEdit
        self.canDelete = canDelete
        self.name = name
        self.title = title
        self.description = description
        self.transport = transport
        self.source = source
        self.isAgentOnly = isAgentOnly
        self.requiresOAuth = requiresOAuth
        self.connectionState = connectionState
        self.authorizationState = authorizationState
        self.inspectionFailed = inspectionFailed
    }
}

public struct MCPConnectionCatalog: Codable, Equatable, Sendable {
    public var connections: [MCPConnection]
    public var fetchedAt: Date

    public init(connections: [MCPConnection], fetchedAt: Date = Date()) {
        self.connections = connections
        self.fetchedAt = fetchedAt
    }
}

/// One of a server's `customUserVars`; the value itself never leaves the server.
public struct MCPCustomVariable: Codable, Equatable, Sendable, Identifiable {
    public var key: String
    public var title: String
    public var description: String
    /// Masked unless the server marks it `sensitive: false`.
    public var isSensitive: Bool
    /// Absent in connections cached before the server could say so.
    public var isOptional: Bool?

    public var id: String { key }

    public init(
        key: String,
        title: String,
        description: String = "",
        isSensitive: Bool = true,
        isOptional: Bool? = nil
    ) {
        self.key = key
        self.title = title
        self.description = description
        self.isSensitive = isSensitive
        self.isOptional = isOptional
    }
}

/// What the user already stored for a server's variables.
public struct MCPSavedVariables: Equatable, Sendable {
    public var flags: [String: Bool]
    /// Only variables that are not sensitive come back with their value.
    public var values: [String: String]

    public init(flags: [String: Bool] = [:], values: [String: String] = [:]) {
        self.flags = flags
        self.values = values
    }
}

/// What a connect (reinitialize) attempt asks of the user next.
public enum MCPConnectOutcome: Equatable, Sendable {
    case connected
    /// The server connects on the next chat turn that uses it.
    case deferred
    case authorize(URL)
    case failed(String)
}

/// The fields of the web's MCP server form. Secrets are never read back, so
/// on edit an empty key or client secret keeps the stored one.
public struct MCPServerDraft: Equatable, Sendable {
    public enum Transport: String, CaseIterable, Sendable {
        case streamableHTTP = "streamable-http"
        case serverSentEvents = "sse"
    }

    public enum AuthKind: String, CaseIterable, Sendable {
        case none
        case apiKey = "service_http"
        case oauth
        case onBehalfOf = "obo"
    }

    public enum KeySource: String, Sendable {
        case admin
        case user
    }

    public enum KeyAuthorization: String, CaseIterable, Sendable {
        case bearer
        case basic
        case custom
    }

    public enum TokenExchange: String, CaseIterable, Sendable {
        case defaultPost = "default_post"
        case basicAuthHeader = "basic_auth_header"
    }

    public var title = ""
    public var description = ""
    public var iconPath = ""
    public var supportName = ""
    public var supportEmail = ""
    public var url = ""
    public var transport = Transport.streamableHTTP
    public var authKind = AuthKind.none
    public var keySource = KeySource.admin
    public var keyAuthorization = KeyAuthorization.bearer
    public var apiKey = ""
    public var customHeader = ""
    public var oauthClientID = ""
    public var oauthClientSecret = ""
    public var oauthAuthorizationURL = ""
    public var oauthTokenURL = ""
    public var oauthScope = ""
    public var tokenExchange: TokenExchange?
    /// OAuth settings the form does not show (`redirect_uri` and the
    /// `*_supported` lists), kept so an edit does not reset them.
    public var oauthRedirectURI = ""
    public var oauthSupportedLists: [String: [String]] = [:]
    public var oboScopes = ""

    public init() {}

    /// `MCP_SERVER_TITLE_PATTERN`: a letter or number first, then letters,
    /// numbers, marks, spaces, hyphens and apostrophes.
    public var isTitleValid: Bool {
        guard let first = title.unicodeScalars.first,
              CharacterSet.alphanumerics.subtracting(.nonBaseCharacters).contains(first) else { return false }
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "'\u{2019} -"))
        return title.unicodeScalars.allSatisfy(allowed.contains)
    }

    /// The web adds `https://` when no scheme is typed.
    public var normalizedURL: String {
        let trimmed = url.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        return trimmed.contains("://") ? trimmed : "https://" + trimmed
    }

    public var isURLValid: Bool {
        guard let url = URL(string: normalizedURL), let host = url.host(), !host.isEmpty else { return false }
        return ["http", "https"].contains(url.scheme?.lowercased() ?? "")
    }
}
