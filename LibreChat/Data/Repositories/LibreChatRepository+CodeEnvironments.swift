import Foundation
import LibreChatDomain
import LibreChatProtocol

extension LibreChatRepository {
    /// Whether the deployment offers code environments at all; an unreadable
    /// endpoints config offers none.
    func codeEnvironmentsAvailable() async -> Bool {
        guard (try? activeAccountID()) != nil,
              let endpoints = try? await runtime.restClient.send(LibreChatAgentToolsAPI.endpoints()) else { return false }
        return LibreChatCodeEnvironmentsAPI.isAvailable(endpoints: endpoints)
    }

    func codeEnvironments() async throws -> CodeEnvironmentList {
        _ = try activeAccountID()
        return try await runtime.restClient.send(LibreChatCodeEnvironmentsAPI.list())
    }

    func codeEnvironmentStatus(id: String) async throws -> CodeEnvironmentStatus {
        _ = try activeAccountID()
        return try await runtime.restClient.send(LibreChatCodeEnvironmentsAPI.status(id: id))
    }

    func pairCodeEnvironment(name: String, controlPlaneID: String) async throws -> CodeEnvironmentPairingResult {
        _ = try activeAccountID()
        return try await runtime.restClient.send(LibreChatCodeEnvironmentsAPI.pair(name: name, controlPlaneID: controlPlaneID))
    }

    func updateCodeEnvironmentPermission(
        id: String,
        category: CodeEnvironmentPermissionCategory,
        value: CodeEnvironmentPermission
    ) async throws -> CodeEnvironmentSummary {
        _ = try activeAccountID()
        return try await runtime.restClient.send(
            LibreChatCodeEnvironmentsAPI.updatePermission(id: id, category: category, value: value)
        ).environment
    }

    func removeCodeEnvironment(id: String) async throws {
        _ = try activeAccountID()
        _ = try await runtime.restClient.send(LibreChatCodeEnvironmentsAPI.remove(id: id))
    }
}
