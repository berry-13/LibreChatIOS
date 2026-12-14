import Foundation
import LibreChatDomain
import LibreChatProtocol

extension LibreChatRepository {
    /// Whether to show Insights and ask the server for it, as the web's
    /// `insightsAvailable` decides from the startup config and the role.
    func insightsAvailable() -> Bool {
        LibreChatInsightsAPI.isAvailable(startup: startupConfiguration, role: activeUserRole)
    }

    func insightsAccess() async throws -> InsightsAccess {
        _ = try activeAccountID()
        return try await runtime.restClient.send(LibreChatInsightsAPI.access())
    }

    func insightsReport(filters: InsightsFilters, scopes: [InsightsScope]) async throws -> InsightsReport {
        _ = try activeAccountID()
        return try await runtime.restClient.send(LibreChatInsightsAPI.report(filters: filters, scopes: scopes))
    }

    func insightsConversations(
        filters: InsightsFilters,
        scopes: [InsightsScope],
        search: String,
        page: Int
    ) async throws -> InsightsConversationsPage {
        _ = try activeAccountID()
        return try await runtime.restClient.send(
            LibreChatInsightsAPI.conversations(filters: filters, scopes: scopes, search: search, page: page)
        )
    }
}
