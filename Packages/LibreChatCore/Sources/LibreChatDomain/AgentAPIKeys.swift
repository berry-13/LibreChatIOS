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
    public var bound: Bool?
    /// The key reaches only chats it has taken part in.
    public var ownChatsOnly: Bool?

    public init(
        id: String,
        name: String,
        keyPrefix: String,
        createdAt: Date? = nil,
        expiresAt: Date? = nil,
        lastUsedAt: Date? = nil,
        bound: Bool? = nil
    ) {
        self.id = id
        self.name = name
        self.keyPrefix = keyPrefix
        self.createdAt = createdAt
        self.expiresAt = expiresAt
        self.lastUsedAt = lastUsedAt
        self.bound = bound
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
    /// Fixed at creation.
    public var ownChatsOnly = false

    public init(name: String, expiresInDays: Int? = defaultExpiryDays, requiresReadyMCPServers: Bool = false) {
        self.name = name
        self.expiresInDays = expiresInDays
        self.requiresReadyMCPServers = requiresReadyMCPServers
    }
}

public struct KeyGrantAgent: Decodable, Identifiable, Sendable {
    public let id: String
    public let name: String?

    public var title: String {
        guard let name, !name.isEmpty else { return id }
        return name
    }
}

/// Personal keys are offered MCP tools only. They cannot pause for approval
/// or receive the standing whole-agent grants available to other subjects.
public struct KeyMCPGrant: Decodable, Sendable {
    public enum State: String, Decodable, Sendable {
        case missing, active, expired, revoked, changed, unsupported
    }

    public struct Offer: Decodable, Sendable {
        public let digest: String
        public let maxLifetimeHours: Int
    }

    public struct Resource: Decodable, Sendable {
        public let serverName: String
        public let url: String
        public let credentialMode: String
        public let issuer: String?
        public let audience: String?
        public let scopes: [String]
    }

    public struct Target: Decodable, Identifiable, Sendable {
        private struct Selection: Decodable, Sendable {
            let tools: [String]
        }

        public let resource: Resource
        private let permittedTools: [Selection]
        public var id: String { resource.serverName }
        public var tools: [String] { Set(permittedTools.flatMap(\.tools)).sorted() }
    }

    public let state: State
    public let revision: String?
    public let expiresAtMs: Double?
    public let targets: [Target]
    public let allowed: [String: [String]]
    public let changed: [String: [String]]
    public let offer: Offer?

    public var expiresAt: Date? { expiresAtMs.map { Date(timeIntervalSince1970: $0 / 1000) } }
    public var canRevoke: Bool { state != .revoked && revision?.isEmpty == false }
}

public struct KeyGrantDraft: Sendable {
    public static let allTools = "sys__all__sys"
    public let grant: KeyMCPGrant
    public var hours = 1
    public private(set) var allowed: [String: Set<String>] = [:]

    public init(grant: KeyMCPGrant) {
        self.grant = grant
        for target in grant.targets {
            let stored = Set(grant.allowed[target.id] ?? [])
            let changed = Set(grant.changed[target.id] ?? [])
            // A whole-server grant would silently reauthorize every changed tool.
            allowed[target.id] = Set(target.tools.filter { tool in
                (stored.contains(Self.allTools) || stored.contains(tool))
                    && (tool == Self.allTools ? changed.isEmpty : !changed.contains(tool))
            })
        }
    }

    public var canConfirm: Bool {
        guard let offer = grant.offer, !offer.digest.isEmpty,
              hours >= 1, hours <= min(8760, offer.maxLifetimeHours),
              Set(grant.targets.map(\.id)).count == grant.targets.count else { return false }
        return allowed.values.contains { !$0.isEmpty }
    }

    public mutating func set(_ tool: String, on server: String, enabled: Bool) {
        guard let target = grant.targets.first(where: { $0.id == server }),
              target.tools.contains(tool) else { return }
        if enabled {
            if tool == Self.allTools {
                allowed[server] = Set(target.tools)
            } else {
                allowed[server, default: []].insert(tool)
            }
        } else {
            allowed[server]?.remove(Self.allTools)
            allowed[server]?.remove(tool)
        }
    }
}
