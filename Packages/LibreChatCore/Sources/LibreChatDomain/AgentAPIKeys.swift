import Foundation

/// A personal API key that runs the owner's agents through LibreChat's
/// remote agents API. The secret is shown once, at creation.
public struct AgentAPIKey: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var name: String
    public var keyPrefix: String
    public var createdAt: Date?
    public var expiresAt: Date?
    public var lastUsedAt: Date?

    public init(
        id: String,
        name: String,
        keyPrefix: String,
        createdAt: Date? = nil,
        expiresAt: Date? = nil,
        lastUsedAt: Date? = nil
    ) {
        self.id = id
        self.name = name
        self.keyPrefix = keyPrefix
        self.createdAt = createdAt
        self.expiresAt = expiresAt
        self.lastUsedAt = lastUsedAt
    }
}

public struct CreatedAgentAPIKey: Equatable, Sendable {
    public var key: AgentAPIKey
    /// The full secret. The server never returns it again.
    public var secret: String

    public init(key: AgentAPIKey, secret: String) {
        self.key = key
        self.secret = secret
    }
}

public struct AgentAPIKeyDraft: Equatable, Sendable {
    /// The web's expiry choices, in days; nil never expires.
    public static let expiryChoices: [Int?] = [7, 30, 90, 365, nil]
    public static let defaultExpiryDays = 30

    public var name: String
    public var expiresInDays: Int?
    /// Refuse runs when an MCP server the agent uses is not ready, instead of
    /// running without it.
    public var requiresReadyMCPServers: Bool

    public init(name: String, expiresInDays: Int? = defaultExpiryDays, requiresReadyMCPServers: Bool = false) {
        self.name = name
        self.expiresInDays = expiresInDays
        self.requiresReadyMCPServers = requiresReadyMCPServers
    }
}
