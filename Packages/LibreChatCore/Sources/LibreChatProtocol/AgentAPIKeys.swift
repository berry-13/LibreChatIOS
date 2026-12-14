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
                mcpStrict: draft.requiresReadyMCPServers ? true : nil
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
    public let lastUsedAt: String?

    public func domainModel() -> AgentAPIKey {
        AgentAPIKey(
            id: id,
            name: name,
            keyPrefix: keyPrefix,
            createdAt: LibreChatAgentAPIKeysAPI.date(createdAt),
            expiresAt: LibreChatAgentAPIKeysAPI.date(expiresAt),
            lastUsedAt: LibreChatAgentAPIKeysAPI.date(lastUsedAt)
        )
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

    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(name, forKey: .name)
        // The web sends an explicit null for keys that never expire.
        try container.encode(expiresAt, forKey: .expiresAt)
        try container.encodeIfPresent(mcpStrict, forKey: .mcpStrict)
    }

    private enum CodingKeys: String, CodingKey { case name, expiresAt, mcpStrict }
}
