import Foundation
import LibreChatDomain

/// `/api/insights`: the access read, the dashboard and its conversation list.
public enum LibreChatInsightsAPI {
    public static let searchMinLength = 3
    public static let searchMaxLength = 200

    /// The web's `insightsAvailable`: whether to ask the server at all.
    /// Administrators read Insights unless `interface.insights` is false;
    /// everyone else once the server advertises `insightsEnabled`. The
    /// server still decides what each of them may read.
    public static func isAvailable(startup: StartupConfigDTO?, role: String?) -> Bool {
        if startup?.insightsEnabled == true { return true }
        let setting = startup?.interface?.objectValue?["insights"]
        let enabled: Bool = if let object = setting?.objectValue {
            object["enabled"] != .bool(false)
        } else {
            setting != .bool(false)
        }
        return role == "ADMIN" && enabled
    }

    public static func access() -> APIRequest<InsightsAccess> {
        APIRequest(path: "api/insights/access", pathComponents: ["api", "insights", "access"])
    }

    public static func report(
        filters: InsightsFilters,
        scopes: [InsightsScope],
        timeZone: TimeZone = .current
    ) -> APIRequest<InsightsReport> {
        APIRequest(
            path: "api/insights",
            pathComponents: ["api", "insights"],
            queryItems: queryItems(filters: filters, scopes: scopes, timeZone: timeZone)
        )
    }

    public static func conversations(
        filters: InsightsFilters,
        scopes: [InsightsScope],
        search: String = "",
        page: Int = 1,
        pageSize: Int? = nil,
        timeZone: TimeZone = .current
    ) -> APIRequest<InsightsConversationsPage> {
        var items = queryItems(filters: filters, scopes: scopes, timeZone: timeZone)
        let trimmed = search.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { items.append(URLQueryItem(name: "search", value: trimmed)) }
        items.append(URLQueryItem(name: "page", value: String(page)))
        if let pageSize { items.append(URLQueryItem(name: "pageSize", value: String(pageSize))) }
        return APIRequest(
            path: "api/insights/conversations",
            pathComponents: ["api", "insights", "conversations"],
            queryItems: items
        )
    }

    /// The web's `useInsightsParams`, in its key order: the resolved scope
    /// (one agent reads as `agents` with that agent), the time zone, then a
    /// custom window or the rolling period.
    public static func queryItems(
        filters: InsightsFilters,
        scopes: [InsightsScope],
        timeZone: TimeZone = .current
    ) -> [URLQueryItem] {
        var items: [URLQueryItem] = []
        switch InsightsScopeChoice.resolve(filters.scope, scopes: scopes) {
        case let .scope(scope):
            items.append(URLQueryItem(name: "scope", value: scope.rawValue))
        case let .agent(id):
            items.append(URLQueryItem(name: "scope", value: InsightsScope.agents.rawValue))
            items.append(URLQueryItem(name: "agentIds", value: id))
        }
        items.append(URLQueryItem(name: "timeZone", value: timeZone.identifier))
        if let custom = filters.custom {
            let formatter = ISO8601DateFormatter()
            formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            items.append(URLQueryItem(name: "range", value: "custom"))
            items.append(URLQueryItem(name: "fromTimestamp", value: formatter.string(from: custom.start)))
            items.append(URLQueryItem(name: "toTimestamp", value: formatter.string(from: custom.end)))
        } else {
            items.append(URLQueryItem(name: "range", value: filters.period.rawValue))
        }
        return items
    }
}
