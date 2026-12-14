import Foundation

/// The rolling periods the web offers (`InsightsRange` without `custom`).
public enum InsightsPeriod: String, CaseIterable, Codable, Hashable, Sendable {
    case day = "24h"
    case week = "7d"
    case month = "30d"

    public var days: Int {
        switch self {
        case .day: 1
        case .week: 7
        case .month: 30
        }
    }
}

/// `all` is every conversation in the tenant, for administrators; `agents`
/// is the activity of the agents the viewer may see insights for.
public enum InsightsScope: String, Codable, Hashable, Sendable {
    case all
    case agents
}

/// What the viewer picked: a scope, or one agent (`agent:<id>` on the web).
public enum InsightsScopeChoice: Hashable, Sendable {
    case scope(InsightsScope)
    case agent(String)

    /// The web's `resolveChoice`: no pick means the most inclusive scope
    /// held, and `all` without that scope falls back to `agents`.
    public static func resolve(_ choice: Self?, scopes: [InsightsScope]) -> Self {
        guard let choice else { return .scope(scopes.first ?? .agents) }
        if choice == .scope(.all), !scopes.contains(.all) { return .scope(.agents) }
        return choice
    }
}

/// The filters every card reads (`insightsFiltersAtom`).
public struct InsightsFilters: Hashable, Sendable {
    public var period: InsightsPeriod
    /// A picked window replaces the rolling period until a period is chosen again.
    public var custom: DateInterval?
    /// Nil until the viewer picks, so the most inclusive scope applies.
    public var scope: InsightsScopeChoice?

    public init(period: InsightsPeriod = .week, custom: DateInterval? = nil, scope: InsightsScopeChoice? = nil) {
        self.period = period
        self.custom = custom
        self.scope = scope
    }
}

public struct InsightsAccess: Codable, Hashable, Sendable {
    public var access: Bool
    /// The scopes this viewer can read, most inclusive first.
    public var scopes: [InsightsScope]

    public init(access: Bool, scopes: [InsightsScope]) {
        self.access = access
        self.scopes = scopes
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        access = try container.decodeIfPresent(Bool.self, forKey: .access) ?? false
        // An unknown scope from a newer server is skipped, not fatal.
        let raw = try container.decodeIfPresent([String].self, forKey: .scopes) ?? []
        scopes = raw.compactMap(InsightsScope.init(rawValue:))
    }
}

public struct InsightsAgent: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var name: String
    public var avatar: String?
}

/// One bucket of the timeline: a day, or an hour for the 24 hour range.
public struct InsightsPoint: Codable, Hashable, Sendable {
    public var date: String
    public var conversations: Int
    public var users: Int
    public var messages: Int
    public var totalTokens: Int
}

public struct InsightsUser: Codable, Hashable, Sendable {
    public var userId: String
    public var name: String
    public var email: String
    public var conversations: Int
    public var messages: Int
}

public struct InsightsChurnedUser: Codable, Hashable, Sendable {
    public var userId: String
    public var name: String
    public var email: String
    public var conversations: Int
    public var messages: Int
    public var firstSeen: String
    public var lastSeen: String
}

public struct InsightsConversation: Codable, Hashable, Sendable, Identifiable {
    public var conversationId: String
    public var title: String
    public var agentId: String
    public var agentName: String
    public var endpoint: String
    public var model: String
    public var date: String
    public var userId: String
    public var name: String
    public var email: String
    public var firstMessage: String
    public var messages: Int
    public var totalTokens: Int

    public var id: String { conversationId }
}

public struct InsightsSummary: Codable, Hashable, Sendable {
    public var totalUsers: Int
    public var totalConversations: Int
    public var totalMessages: Int
    public var totalTokens: Int
    /// Spend in USD from recorded transactions; nil when none were recorded.
    public var totalCost: Double?
    /// Accounts created in the period; only for the `all` scope.
    public var newUsers: Int?

    /// Nothing happened in the window.
    public var isIdle: Bool { totalMessages == 0 && totalConversations == 0 }
}

public struct InsightsModel: Codable, Hashable, Sendable {
    public var model: String
    public var messages: Int
    public var promptTokens: Int
    public var completionTokens: Int
    public var totalTokens: Int
    public var cost: Double?
}

public struct InsightsEndpoint: Codable, Hashable, Sendable {
    public var endpoint: String
    public var conversations: Int
}

public struct InsightsAgentStats: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var name: String
    public var avatar: String?
    public var conversations: Int
    public var users: Int
}

public struct InsightsQuality: Codable, Hashable, Sendable {
    public var responses: Int
    public var errors: Int
    public var positive: Int
    public var negative: Int
}

public struct InsightsRange: Codable, Hashable, Sendable {
    public var from: String
    public var to: String
    /// `hour` or `day`.
    public var bucket: String
}

public struct InsightsReport: Codable, Hashable, Sendable {
    public var scope: InsightsScope
    public var agents: [InsightsAgent]
    public var range: InsightsRange
    public var summary: InsightsSummary
    public var previous: InsightsSummary
    public var timeline: [InsightsPoint]
    /// The comparison window's buckets, oldest first: bucket i pairs with `timeline[i]`.
    public var previousTimeline: [InsightsPoint]
    public var models: [InsightsModel]
    public var endpoints: [InsightsEndpoint]
    public var topAgents: [InsightsAgentStats]
    /// Messages people sent, by weekday (0 is Sunday) then hour, in the viewer's time zone.
    public var heatmap: [[Int]]
    public var quality: InsightsQuality
    public var topUsers: [InsightsUser]
    public var churnedUsers: [InsightsChurnedUser]

    /// The web shows its empty state only when both windows are idle and
    /// nobody went quiet.
    public var isEmpty: Bool {
        summary.isIdle && previous.isIdle && churnedUsers.isEmpty
    }
}

public struct InsightsConversationsPage: Codable, Hashable, Sendable {
    public var conversations: [InsightsConversation]
    public var page: Int
    public var pageSize: Int
    public var pages: Int
    public var total: Int
}

public enum InsightsFormat {
    /// The change against the previous period, or nil with nothing to compare.
    public static func change(current: Double, previous: Double) -> Double? {
        guard previous > 0 else { return nil }
        return (current - previous) / previous
    }

    /// A bucket key (`2026-12-08` or `2026-12-08T14`) as the local instant it
    /// starts at, or nil for a key that names no real date.
    public static func bucketDate(_ key: String, calendar: Calendar = .current) -> Date? {
        let parts = key.split(separator: "T", omittingEmptySubsequences: false)
        guard parts.count <= 2 else { return nil }
        let ymd = parts[0].split(separator: "-", omittingEmptySubsequences: false)
        guard ymd.count == 3, ymd[0].count == 4, ymd[1].count == 2, ymd[2].count == 2,
              let year = Int(ymd[0]), let month = Int(ymd[1]), let day = Int(ymd[2]) else { return nil }
        var hour = 0
        if parts.count == 2 {
            guard parts[1].count == 2, let value = Int(parts[1]) else { return nil }
            hour = value
        }
        let components = DateComponents(year: year, month: month, day: day, hour: hour)
        guard let date = calendar.date(from: components) else { return nil }
        let check = calendar.dateComponents([.month, .day], from: date)
        return check.month == month && check.day == day ? date : nil
    }
}
