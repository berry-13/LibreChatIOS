import Foundation

/// A passkey registered to a local account, as `GET /api/auth/passkey`
/// summarizes it.
public struct Passkey: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var name: String
    /// `multiDevice` for a synced passkey, `singleDevice` for a hardware key.
    public var deviceType: String?
    public var backedUp: Bool
    public var createdAt: Date?
    public var lastUsedAt: Date?

    public init(
        id: String,
        name: String,
        deviceType: String? = nil,
        backedUp: Bool = false,
        createdAt: Date? = nil,
        lastUsedAt: Date? = nil
    ) {
        self.id = id
        self.name = name
        self.deviceType = deviceType
        self.backedUp = backedUp
        self.createdAt = createdAt
        self.lastUsedAt = lastUsedAt
    }
}
