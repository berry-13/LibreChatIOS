import Foundation
@testable import LibreChatDomain
import Testing
@testable import LibreChatProtocol

/// `GET /api/balance` and `GET /api/banner` as LibreChat dev 65c6a93 answers
/// them, and the summary the web client derives from a balance.
struct BalanceContractTests {
    private let url = URL(string: "https://chat.example.com/api/balance")!

    @Test func anchoredResetBalanceSummarizesLikeTheWebClient() throws {
        let body = #"""
        {"tokenCredits":2500,"autoRefillEnabled":true,"refillIntervalValue":1,"refillIntervalUnit":"weeks",
         "lastRefill":"2026-12-07T00:00:00.000Z","refillAmount":10000,"refillMode":"reset",
         "refillAnchor":"2026-11-02T00:00:00Z","allotment":10000,"allottedAt":"2026-12-07T00:00:00.000Z"}
        """#
        let response = HTTPResponse(data: Data(body.utf8), statusCode: 200, headers: [:], finalURL: url)
        let balance = try #require(try LibreChatBalanceAPI.balance(from: response))
        let summary = BalanceSummary(balance: balance, startBalance: 20_000)

        #expect(summary.allotment == 10_000)
        #expect(summary.usedPercent == 75)
        #expect(summary.tone == .normal)
        #expect(summary.refillsByReset)
        #expect(summary.anchored)
        // The next Monday boundary after the last refill.
        #expect(summary.nextRefill == ISO8601DateFormatter().date(from: "2026-12-14T00:00:00Z"))
    }

    @Test func emptyBalanceAndBannerResponsesMeanNothingToShow() throws {
        let disabled = HTTPResponse(data: Data(), statusCode: 204, headers: [:], finalURL: url)
        #expect(try LibreChatBalanceAPI.balance(from: disabled) == nil)
        #expect(try LibreChatBalanceAPI.banner(from: Data("null".utf8)) == nil)

        let banner = try LibreChatBalanceAPI.banner(
            from: Data(#"{"bannerId":"b1","message":"Maintenance <b>tonight</b>","persistable":false}"#.utf8)
        )
        #expect(banner == ServerBanner(bannerId: "b1", message: "Maintenance <b>tonight</b>", persistable: false))
    }

    @Test func rollingMonthlyRefillOverflowsLikeTheServer() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let last = try #require(calendar.date(from: DateComponents(year: 2027, month: 1, day: 31, hour: 12)))
        let next = BalanceRefillSchedule.eligibility(after: last, value: 1, unit: .months)
        #expect(next == calendar.date(from: DateComponents(year: 2027, month: 3, day: 3, hour: 12)))
    }

    @Test func drainedBalanceReadsAsFullyUsed() {
        let summary = BalanceSummary(balance: UserBalance(tokenCredits: 0), startBalance: 20_000)
        #expect(summary.usedPercent == 100)
        #expect(summary.tone == .danger)
    }
}
