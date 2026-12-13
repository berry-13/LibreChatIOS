import LibreChatDomain
import LibreChatProtocol
import XCTest
@testable import LibreChat

/// In-memory secret store for tests that construct `AuthSession` directly.
/// The production default (`MirroredSecretStore`) writes to the Keychain and
/// a file mirror under the shared "session.shared" key, which leaks session
/// state between tests and across test runs.
actor InMemorySessionStore: SecretStore {
    private var values: [String: Data] = [:]

    func data(for key: String) -> Data? { values[key] }
    func set(_ data: Data, for key: String) { values[key] = data }
    func remove(_ key: String) { values[key] = nil }
}

extension AuthSession {
    /// Convenience for tests: an `AuthSession` whose durable session storage
    /// is private to this instance, so tests never observe or mutate the
    /// process-wide Keychain/file mirror.
    static func isolated(
        transport: HTTPTransport,
        observability: ProtocolObservability = .disabled
    ) -> AuthSession {
        AuthSession(
            transport: transport,
            secretStore: InMemorySessionStore(),
            observability: observability
        )
    }
}
