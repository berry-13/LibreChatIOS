import LibreChatDomain
import LibreChatProtocol
import XCTest
@testable import LibreChat

actor RepositorySecretStore: SecretStore {
    private var values: [String: Data] = [:]
    func data(for key: String) -> Data? { values[key] }
    func set(_ data: Data, for key: String) { values[key] = data }
    func remove(_ key: String) { values[key] = nil }
}
