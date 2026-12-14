import Foundation
import LibreChatDomain
import Testing
@testable import LibreChatProtocol

/// The web's Insights params (`useInsightsParams`), availability and payload.
struct InsightsContractTests {
    @Test func paramsAndAvailabilityMatchTheWeb() throws {
        let zone = try #require(TimeZone(identifier: "Europe/Rome"))
        func query(_ filters: InsightsFilters, _ scopes: [InsightsScope]) -> [String: String] {
            Dictionary(uniqueKeysWithValues: LibreChatInsightsAPI.queryItems(filters: filters, scopes: scopes, timeZone: zone)
                .map { ($0.name, $0.value ?? "") })
        }
        // No pick takes the most inclusive scope held; `all` without it falls back.
        #expect(query(InsightsFilters(), [.all, .agents]) == ["scope": "all", "timeZone": "Europe/Rome", "range": "7d"])
        #expect(query(InsightsFilters(scope: .scope(.all)), [.agents])["scope"] == "agents")
        let agent = query(InsightsFilters(period: .day, scope: .agent("a1")), [.agents])
        #expect(agent["scope"] == "agents" && agent["agentIds"] == "a1" && agent["range"] == "24h")
        let window = DateInterval(start: Date(timeIntervalSince1970: 0), duration: 86_400)
        let custom = query(InsightsFilters(custom: window), [.agents])
        #expect(custom["range"] == "custom" && custom["fromTimestamp"] == "1970-01-01T00:00:00.000Z")

        var startup = StartupConfigDTO()
        #expect(LibreChatInsightsAPI.isAvailable(startup: startup, role: "ADMIN"))
        #expect(!LibreChatInsightsAPI.isAvailable(startup: startup, role: "USER"))
        startup.interface = .object(["insights": .object(["enabled": .bool(false)])])
        #expect(!LibreChatInsightsAPI.isAvailable(startup: startup, role: "ADMIN"))
        startup.insightsEnabled = true
        #expect(LibreChatInsightsAPI.isAvailable(startup: startup, role: "USER"))
    }

    @Test func reportDecodesWithNullableSpend() throws {
        let report = try JSONDecoder().decode(InsightsReport.self, from: Data(#"""
        {"scope": "agents", "agents": [{"id": "a1", "name": "Helper"}],
         "range": {"from": "2026-12-07", "to": "2026-12-14", "bucket": "day"},
         "summary": {"totalUsers": 2, "totalConversations": 3, "totalMessages": 9, "totalTokens": 1200, "totalCost": null, "newUsers": null},
         "previous": {"totalUsers": 0, "totalConversations": 0, "totalMessages": 0, "totalTokens": 0, "totalCost": 0.5, "newUsers": null},
         "timeline": [{"date": "2026-12-08", "conversations": 3, "users": 2, "messages": 9, "totalTokens": 1200}],
         "previousTimeline": [], "models": [], "endpoints": [],
         "topAgents": [{"id": "a1", "name": "Helper", "conversations": 3, "users": 2}],
         "heatmap": [[0, 1]], "quality": {"responses": 4, "errors": 0, "positive": 1, "negative": 0},
         "topUsers": [], "churnedUsers": []}
        """#.utf8))
        #expect(report.summary.totalCost == nil && report.previous.totalCost == 0.5)
        #expect(!report.isEmpty && report.topAgents.first?.name == "Helper")
        #expect(InsightsFormat.change(current: 3, previous: 0) == nil)
        #expect(InsightsFormat.bucketDate("2026-02-30") == nil && InsightsFormat.bucketDate("2026-12-08T14") != nil)

        let access = try JSONDecoder().decode(InsightsAccess.self, from: Data(#"{"access": true, "scopes": ["all", "future", "agents"]}"#.utf8))
        #expect(access.scopes == [InsightsScope.all, .agents])
    }
}
