import Foundation
import LibreChatDomain
import LibreChatProtocol
import Observation

/// The Insights screen's state, as the web's `Insights` reads it: the access
/// read decides the scopes, the filters decide the report.
@Observable
@MainActor
final class InsightsScreenModel {
    enum Access: Hashable {
        case loading
        /// A lookup that failed is not a refusal: it can be retried.
        case failed(String)
        /// A 403 or 404, or no scope held.
        case denied
        case granted([InsightsScope])
    }

    private let repository: LibreChatRepository
    private let onUnauthorized: @MainActor () async -> Void

    var access: Access = .loading
    var filters = InsightsFilters()
    private(set) var report: InsightsReport?
    private(set) var reportError: String?
    private(set) var isForbidden = false
    private(set) var isLoadingReport = false
    private var reportRequest = UUID()

    init(repository: LibreChatRepository, onUnauthorized: @escaping @MainActor () async -> Void) {
        self.repository = repository
        self.onUnauthorized = onUnauthorized
    }

    var scopes: [InsightsScope] {
        if case let .granted(scopes) = access { return scopes }
        return []
    }

    var resolvedScope: InsightsScopeChoice {
        InsightsScopeChoice.resolve(filters.scope, scopes: scopes)
    }

    var isSingleAgent: Bool {
        if case .agent = resolvedScope { return true }
        return false
    }

    func loadAccess() async {
        do {
            let result = try await repository.insightsAccess()
            access = result.scopes.isEmpty ? .denied : .granted(result.scopes)
        } catch {
            if error.isUnauthorized { await onUnauthorized() }
            let status = Self.status(of: error)
            access = status == 403 || status == 404 ? .denied : .failed("Insights could not be loaded. Try again.")
        }
    }

    func loadReport() async {
        guard case let .granted(scopes) = access else { return }
        let requested = filters
        let request = UUID()
        reportRequest = request
        isLoadingReport = true
        // Only the latest request settles the loading state: an obsolete
        // one resuming after cancellation must not end its replacement's.
        defer { if reportRequest == request { isLoadingReport = false } }
        do {
            let next = try await repository.insightsReport(filters: requested, scopes: scopes)
            guard requested == filters else { return }
            report = next
            reportError = nil
            isForbidden = false
        } catch is CancellationError {
            return
        } catch {
            guard requested == filters else { return }
            if error.isUnauthorized { await onUnauthorized() }
            isForbidden = Self.status(of: error) == 403
            // An agent picked earlier and since deleted or taken away answers
            // 403: the widest scope held takes its place.
            if isForbidden, case .agent = resolvedScope {
                filters.scope = nil
                return
            }
            reportError = isForbidden
                ? "You do not have access to insights for these agents."
                : "Insights could not be loaded. Try again."
        }
    }

    func conversations(search: String, page: Int) async throws -> InsightsConversationsPage {
        do {
            return try await repository.insightsConversations(
                filters: filters,
                scopes: scopes,
                search: search,
                page: page
            )
        } catch {
            if error.isUnauthorized { await onUnauthorized() }
            throw error
        }
    }

    /// The query a typed value asks for: trimmed and capped, and none until
    /// it is long enough (the web's `toQuery`).
    static func searchQuery(_ input: String) -> String {
        let trimmed = String(input.trimmingCharacters(in: .whitespacesAndNewlines).prefix(LibreChatInsightsAPI.searchMaxLength))
        return trimmed.count >= LibreChatInsightsAPI.searchMinLength ? trimmed : ""
    }

    private static func status(of error: Error) -> Int? {
        if case let LibreChatProtocolError.httpStatus(status, _, _) = error { return status }
        return nil
    }
}
