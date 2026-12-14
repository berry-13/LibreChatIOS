import Foundation
import LibreChatDomain
import LibreChatProtocol

extension LibreChatRepository {
    func passkeys() async throws -> [Passkey] {
        try await runtime.restClient.send(LibreChatPasskeysAPI.list()).passkeys.map { $0.domainModel() }
    }

    func renamePasskey(id: String, to name: String) async throws -> Passkey {
        try await runtime.restClient.send(LibreChatPasskeysAPI.rename(id: id, to: name)).passkey.domainModel()
    }

    func removePasskey(id: String, password: String) async throws {
        _ = try await runtime.restClient.send(LibreChatPasskeysAPI.remove(id: id, password: password))
    }
}
