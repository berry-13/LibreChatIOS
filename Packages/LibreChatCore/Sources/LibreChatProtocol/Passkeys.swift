import Foundation
import LibreChatDomain

/// Passkey management on LibreChat dev 65c6a93. Registration and sign-in
/// ceremonies are not part of this client yet.
public enum LibreChatPasskeysAPI {
    public static func list() -> APIRequest<PasskeyListDTO> {
        APIRequest(path: "api/auth/passkey", retryPolicy: .idempotent(maximumAttempts: 2))
    }

    public static func rename(id: String, to name: String) throws -> APIRequest<PasskeyEnvelopeDTO> {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw LibreChatProtocolError.encoding("A passkey needs a name.") }
        return try APIRequest(
            method: .patch,
            path: "api/auth/passkey/\(id)",
            pathComponents: ["api", "auth", "passkey", id],
            body: ["name": trimmed],
            retryPolicy: .never
        )
    }

    /// Removing a passkey takes the account password, so a stolen access
    /// token cannot strip a credential. Accounts without a password send none.
    public static func remove(id: String, password: String?) throws -> APIRequest<EmptyResponse> {
        try APIRequest(
            method: .delete,
            path: "api/auth/passkey/\(id)",
            pathComponents: ["api", "auth", "passkey", id],
            body: PasskeyRemovalDTO(password: password?.isEmpty == false ? password : nil),
            retryPolicy: .never
        )
    }
}

public struct PasskeyListDTO: Decodable, Sendable {
    public let passkeys: [PasskeyDTO]
}

public struct PasskeyEnvelopeDTO: Decodable, Sendable {
    public let passkey: PasskeyDTO
}

public struct PasskeyDTO: Decodable, Sendable {
    public let id: String
    public let name: String?
    public let deviceType: String?
    public let backedUp: Bool?
    public let createdAt: String?
    public let lastUsedAt: String?

    public func domainModel() -> Passkey {
        Passkey(
            id: id,
            name: name?.isEmpty == false ? name ?? "" : "Passkey",
            deviceType: deviceType,
            backedUp: backedUp == true,
            createdAt: createdAt.flatMap(Self.date),
            lastUsedAt: lastUsedAt.flatMap(Self.date)
        )
    }

    private static func date(_ value: String) -> Date? {
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return fractional.date(from: value) ?? ISO8601DateFormatter().date(from: value)
    }
}

private struct PasskeyRemovalDTO: Encodable {
    let password: String?
}
