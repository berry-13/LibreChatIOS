import Foundation
import LibreChatDomain

/// `/api/api-keys` on LibreChat dev 65c6a93, gated by `REMOTE_AGENTS.USE`.
public enum LibreChatAgentAPIKeysAPI {
    public static func list() -> APIRequest<AgentAPIKeyListDTO> {
        APIRequest(path: "api/api-keys", retryPolicy: .idempotent(maximumAttempts: 2))
    }

    public static func create(_ draft: AgentAPIKeyDraft, now: Date = Date()) throws -> APIRequest<AgentAPIKeyDTO> {
        let name = draft.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else {
            throw LibreChatProtocolError.encoding("An API key needs a name.")
        }
        let expiresAt = draft.expiresInDays.map { days in
            timestamp(now.addingTimeInterval(Double(days) * 86_400))
        }
        return try APIRequest(
            method: .post,
            path: "api/api-keys",
            body: AgentAPIKeyCreateDTO(
                name: name,
                expiresAt: expiresAt,
                mcpStrict: draft.requiresReadyMCPServers ? true : nil,
                ownChatsOnly: draft.ownChatsOnly ? true : nil
            ),
            retryPolicy: .never
        )
    }

    public static func delete(id: String) -> APIRequest<EmptyResponse> {
        APIRequest(
            method: .delete,
            path: "api/api-keys/\(id)",
            pathComponents: ["api", "api-keys", id],
            retryPolicy: .never
        )
    }

    static func timestamp(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.string(from: date)
    }

    static func date(_ value: String?) -> Date? {
        guard let value else { return nil }
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return fractional.date(from: value) ?? ISO8601DateFormatter().date(from: value)
    }
}

public struct AgentAPIKeyListDTO: Decodable, Sendable {
    public let grants: Bool?
    public let keys: [AgentAPIKeyDTO]

    public func domainModel() -> [AgentAPIKey] {
        keys.map { $0.domainModel() }
    }
}

public struct AgentAPIKeyDTO: Decodable, Sendable {
    public let id: String
    public let name: String
    public let keyPrefix: String
    /// Present only in the creation response.
    public let key: String?
    public let createdAt: String?
    public let expiresAt: String?
    public let bound: Bool?
    public let lastUsedAt: String?
    public let ownChatsOnly: Bool?

    public func domainModel() -> AgentAPIKey {
        var key = AgentAPIKey(
            id: id,
            name: name,
            keyPrefix: keyPrefix,
            createdAt: LibreChatAgentAPIKeysAPI.date(createdAt),
            expiresAt: LibreChatAgentAPIKeysAPI.date(expiresAt),
            lastUsedAt: LibreChatAgentAPIKeysAPI.date(lastUsedAt),
            bound: bound
        )
        key.ownChatsOnly = ownChatsOnly
        return key
    }

    public func createdKey() throws -> CreatedAgentAPIKey {
        guard let key, !key.isEmpty else { throw LibreChatProtocolError.invalidResponse }
        return CreatedAgentAPIKey(key: domainModel(), secret: key)
    }
}

private struct AgentAPIKeyCreateDTO: Encodable {
    let name: String
    let expiresAt: String?
    let mcpStrict: Bool?
    let ownChatsOnly: Bool?

    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(name, forKey: .name)
        // The web sends an explicit null for keys that never expire.
        try container.encode(expiresAt, forKey: .expiresAt)
        try container.encodeIfPresent(mcpStrict, forKey: .mcpStrict)
        try container.encodeIfPresent(ownChatsOnly, forKey: .ownChatsOnly)
    }

    private enum CodingKeys: String, CodingKey { case name, expiresAt, mcpStrict, ownChatsOnly }
}

public struct KeyGrantAgentsDTO: Decodable, Sendable {
    public let agents: [KeyGrantAgent]
}

extension LibreChatAgentAPIKeysAPI {
    public static func grantAgents() -> APIRequest<KeyGrantAgentsDTO> {
        APIRequest(path: "api/api-keys/agents")
    }

    private static func grantPath(keyID: String, agentID: String) throws -> [String] {
        guard AgentID(rawValue: keyID).isSafePathComponent,
              AgentID(rawValue: agentID).isSafePathComponent else {
            throw LibreChatProtocolError.encoding("Invalid key or agent identifier.")
        }
        return ["api", "api-keys", keyID, "agents", agentID, "mcp-consent"]
    }

    public static func grant(keyID: String, agentID: String) throws -> APIRequest<KeyMCPGrant> {
        let path = try grantPath(keyID: keyID, agentID: agentID)
        return APIRequest(path: path.joined(separator: "/"), pathComponents: path)
    }

    public static func confirmGrant(
        keyID: String, agentID: String, draft: KeyGrantDraft
    ) throws -> APIRequest<KeyMCPGrant> {
        guard draft.canConfirm, let offer = draft.grant.offer else {
            throw LibreChatProtocolError.encoding("Choose tools and a valid grant duration.")
        }
        let path = try grantPath(keyID: keyID, agentID: agentID)
        let body: [String: JSONValue] = [
            "offerDigest": .string(offer.digest),
            "expectedRevision": draft.grant.revision.map(JSONValue.string) ?? .null,
            "lifetimeHours": .number(Double(draft.hours)),
            "allow": .object(draft.allowed.mapValues { .array($0.sorted().map(JSONValue.string)) }),
            "ask": .object([:]),
            "tools": .array([])
        ]
        return try APIRequest(
            method: .post, path: path.joined(separator: "/"), pathComponents: path,
            body: body, retryPolicy: .never
        )
    }

    public static func revokeGrant(
        keyID: String, agentID: String, grant: KeyMCPGrant
    ) throws -> APIRequest<EmptyResponse> {
        guard grant.canRevoke, let revision = grant.revision else {
            throw LibreChatProtocolError.encoding("This grant cannot be revoked.")
        }
        let path = try grantPath(keyID: keyID, agentID: agentID)
        return try APIRequest(
            method: .delete, path: path.joined(separator: "/"), pathComponents: path,
            body: ["expectedRevision": revision], retryPolicy: .never
        )
    }
}
