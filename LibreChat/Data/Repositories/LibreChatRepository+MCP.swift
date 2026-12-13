import Foundation
import LibreChatDomain
import LibreChatProtocol

extension LibreChatRepository {
    func mcpConnections() async throws -> MCPConnectionCatalog {
        _ = try activeAccountID()
        async let servers = runtime.restClient.send(LibreChatMCPAPI.servers())
        async let statuses = runtime.restClient.send(LibreChatMCPAPI.connectionStatuses())
        return try await LibreChatMCPMapper.catalog(
            servers: servers,
            statuses: statuses
        )
    }
}
