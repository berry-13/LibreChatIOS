import Foundation

/// How the deployment presents balance figures (`balance.display`).
public enum BalanceDisplayMode: String, Codable, Equatable, Sendable {
    case credits
    case currency
    case percent
}

/// The post-login `balance` block of LibreChat's startup config, plus the
/// `interface.currency` override that the currency display uses.
public struct BalanceConfiguration: Codable, Equatable, Sendable {
    public var enabled: Bool
    public var display: BalanceDisplayMode
    public var startBalance: Double?
    public var currencyCode: String?
    public var currencyRate: Double?

    public init(
        enabled: Bool,
        display: BalanceDisplayMode = .credits,
        startBalance: Double? = nil,
        currencyCode: String? = nil,
        currencyRate: Double? = nil
    ) {
        self.enabled = enabled
        self.display = display
        self.startBalance = startBalance
        self.currencyCode = currencyCode
        self.currencyRate = currencyRate
    }
}

public enum BalanceRefillUnit: String, Codable, Equatable, Sendable {
    case seconds, minutes, hours, days, weeks, months
}

/// `GET /api/balance` for the signed-in account.
public struct UserBalance: Codable, Equatable, Sendable {
    public var tokenCredits: Double
    public var autoRefillEnabled: Bool
    public var refillIntervalValue: Double?
    public var refillIntervalUnit: BalanceRefillUnit?
    public var lastRefill: Date?
    public var refillAmount: Double?
    /// `reset` replaces the allowance each period; `add` tops it up.
    public var refillsByReset: Bool
    public var refillAnchor: String?
    public var allotment: Double?
    public var allottedAt: Date?

    public init(
        tokenCredits: Double,
        autoRefillEnabled: Bool = false,
        refillIntervalValue: Double? = nil,
        refillIntervalUnit: BalanceRefillUnit? = nil,
        lastRefill: Date? = nil,
        refillAmount: Double? = nil,
        refillsByReset: Bool = false,
        refillAnchor: String? = nil,
        allotment: Double? = nil,
        allottedAt: Date? = nil
    ) {
        self.tokenCredits = tokenCredits
        self.autoRefillEnabled = autoRefillEnabled
        self.refillIntervalValue = refillIntervalValue
        self.refillIntervalUnit = refillIntervalUnit
        self.lastRefill = lastRefill
        self.refillAmount = refillAmount
        self.refillsByReset = refillsByReset
        self.refillAnchor = refillAnchor
        self.allotment = allotment
        self.allottedAt = allottedAt
    }
}

/// One reading of the balance, computed the way LibreChat's web
/// `summarizeBalance` does so both clients show the same figures.
public struct BalanceSummary: Equatable, Sendable {
    public enum Tone: Equatable, Sendable { case normal, warning, danger }

    /// Share of the allotment spent at which the balance reads as running low.
    public static let warningPercent = 90

    public let credits: Double
    /// Credits the current period started with: the stored grant, else the
    /// refill amount under auto-refill, else the starting balance.
    public let allotment: Double?
    /// Whole percent spent, floored and capped at 99 while credits remain.
    public let usedPercent: Int?
    public let tone: Tone
    public let refillAmount: Double?
    public let refillsByReset: Bool
    public let nextRefill: Date?
    /// Periods fall on fixed calendar boundaries, so the reset reads as a date.
    public let anchored: Bool

    public init(balance: UserBalance, startBalance: Double?) {
        let credits = balance.tokenCredits.isFinite ? balance.tokenCredits : 0
        let refillAmount = balance.autoRefillEnabled ? Self.positive(balance.refillAmount) : nil
        let allotment = Self.grantedAllotment(balance) ?? refillAmount ?? Self.positive(startBalance)
        let usedPercent: Int?
        if credits <= 0 {
            usedPercent = 100
        } else if let allotment {
            usedPercent = min(max(Int(((1 - credits / allotment) * 100).rounded(.down)), 0), 99)
        } else {
            usedPercent = nil
        }
        self.credits = credits
        self.allotment = allotment
        self.usedPercent = usedPercent
        if credits <= 0 {
            tone = .danger
        } else if let usedPercent, usedPercent >= Self.warningPercent {
            tone = .warning
        } else {
            tone = .normal
        }
        self.refillAmount = refillAmount
        refillsByReset = balance.refillsByReset
        nextRefill = balance.autoRefillEnabled ? BalanceRefillSchedule.nextRefill(for: balance) : nil
        anchored = balance.autoRefillEnabled && BalanceRefillSchedule.Anchor(balance.refillAnchor) != nil
    }

    /// A stored grant counts only when it was made at or after the last
    /// refill; a later refill means another writer replaced the period.
    private static func grantedAllotment(_ balance: UserBalance) -> Double? {
        guard let allotment = positive(balance.allotment), let allottedAt = balance.allottedAt else { return nil }
        guard let lastRefill = balance.lastRefill else { return nil }
        return allottedAt < lastRefill ? nil : allotment
    }

    private static func positive(_ value: Double?) -> Double? {
        guard let value, value.isFinite, value > 0 else { return nil }
        return value
    }
}

/// Port of LibreChat's refill schedule (`packages/data-provider/src/balance.ts`).
public enum BalanceRefillSchedule {
    public struct Anchor: Equatable, Sendable {
        /// The anchor instant.
        public let time: Date
        /// The anchor's UTC offset; monthly periods keep its wall-clock day.
        public let offsetSeconds: Int

        public init?(_ value: String?) {
            guard let value,
                  let match = value.wholeMatch(of: Self.pattern) else { return nil }
            let numbers = [match.1, match.2, match.3, match.4, match.5].map { Int($0) ?? -1 }
            let second = match.6.flatMap { Int($0) } ?? 0
            let millis = match.7.map { Int(String($0).padding(toLength: 3, withPad: "0", startingAt: 0)) ?? 0 } ?? 0
            var offset = 0
            if let sign = match.9, let hours = match.10.flatMap({ Int($0) }), let minutes = match.11.flatMap({ Int($0) }) {
                offset = (sign == "-" ? -1 : 1) * (hours * 60 + minutes) * 60
            }
            var components = DateComponents()
            components.year = numbers[0]
            components.month = numbers[1]
            components.day = numbers[2]
            components.hour = numbers[3]
            components.minute = numbers[4]
            components.second = second
            guard (1...12).contains(numbers[1]), numbers[3] <= 23, numbers[4] <= 59, second <= 59,
                  abs(offset) <= 14 * 3_600,
                  let wall = BalanceRefillSchedule.utc.date(from: components),
                  BalanceRefillSchedule.utc.component(.day, from: wall) == numbers[2] else { return nil }
            time = wall.addingTimeInterval(Double(millis) / 1_000 - Double(offset))
            offsetSeconds = offset
        }

        nonisolated(unsafe) private static let pattern =
            /(\d{4})-(\d{2})-(\d{2})T(\d{2}):(\d{2})(?::(\d{2})(?:\.(\d{1,3})\d*)?)?(Z|([+-])(\d{2}):(\d{2}))/
    }

    public static func nextRefill(for balance: UserBalance) -> Date? {
        guard let last = balance.lastRefill,
              let value = balance.refillIntervalValue,
              let unit = balance.refillIntervalUnit else { return nil }
        if let anchor = Anchor(balance.refillAnchor) {
            return anchoredBoundary(after: last, anchor: anchor, value: value, unit: unit)
        }
        return eligibility(after: last, value: value, unit: unit)
    }

    /// Rolling periods add the interval in the viewer's calendar the way
    /// the server's `Date` setters do: a day past the end of the target
    /// month overflows into the next one (January 31 plus a month is March 3
    /// in a common year) instead of clamping.
    static func eligibility(after last: Date, value: Double, unit: BalanceRefillUnit) -> Date? {
        let amount = Int(value)
        // JavaScript dates are Gregorian in the local time zone, whatever
        // calendar the device displays.
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        var parts = calendar.dateComponents(
            [.era, .year, .month, .day, .hour, .minute, .second, .nanosecond],
            from: last
        )
        switch unit {
        case .seconds: parts.second = (parts.second ?? 0) + amount
        case .minutes: parts.minute = (parts.minute ?? 0) + amount
        case .hours: parts.hour = (parts.hour ?? 0) + amount
        case .days: parts.day = (parts.day ?? 0) + amount
        case .weeks: parts.day = (parts.day ?? 0) + amount * 7
        case .months: parts.month = (parts.month ?? 0) + amount
        }
        // Calendar resolves out-of-range fields leniently, carrying the excess.
        return calendar.date(from: parts)
    }

    static func anchoredBoundary(after: Date, anchor: Anchor, value: Double, unit: BalanceRefillUnit) -> Date? {
        guard value > 0, value == value.rounded() else { return nil }
        let from = after.timeIntervalSince1970
        let start = anchor.time.timeIntervalSince1970
        let seconds: Double
        switch unit {
        case .seconds: seconds = 1
        case .minutes: seconds = 60
        case .hours: seconds = 3_600
        case .days: seconds = 86_400
        case .weeks: seconds = 604_800
        case .months:
            let months = Int(value)
            let wall = utc.dateComponents([.year, .month], from: after.addingTimeInterval(Double(anchor.offsetSeconds)))
            let anchorWall = utc.dateComponents(
                [.year, .month],
                from: anchor.time.addingTimeInterval(Double(anchor.offsetSeconds))
            )
            let elapsed = ((wall.year ?? 0) - (anchorWall.year ?? 0)) * 12 + ((wall.month ?? 0) - (anchorWall.month ?? 0))
            var k = Int((Double(elapsed) / Double(months)).rounded(.down))
            while monthlyBoundary(anchor, months: k * months) <= from { k += 1 }
            while monthlyBoundary(anchor, months: (k - 1) * months) > from { k -= 1 }
            return Date(timeIntervalSince1970: monthlyBoundary(anchor, months: k * months))
        }
        let step = value * seconds
        let k = ((from - start) / step).rounded(.down) + 1
        return Date(timeIntervalSince1970: start + k * step)
    }

    /// The anchor's wall-clock day `months` later, clamped to the month's
    /// last day, at the anchor's offset.
    private static func monthlyBoundary(_ anchor: Anchor, months: Int) -> TimeInterval {
        let wall = anchor.time.addingTimeInterval(Double(anchor.offsetSeconds))
        var parts = utc.dateComponents([.year, .month, .day, .hour, .minute, .second, .nanosecond], from: wall)
        let day = parts.day ?? 1
        parts.day = 1
        guard let firstOfMonth = utc.date(from: parts),
              let shifted = utc.date(byAdding: .month, value: months, to: firstOfMonth),
              let length = utc.range(of: .day, in: .month, for: shifted)?.count,
              let boundary = utc.date(byAdding: .day, value: min(day, length) - 1, to: shifted) else {
            return .infinity
        }
        return boundary.timeIntervalSince1970 - Double(anchor.offsetSeconds)
    }

    fileprivate static let utc: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .gmt
        return calendar
    }()
}

/// The site banner from `GET /api/banner`.
public struct ServerBanner: Codable, Equatable, Sendable {
    public var bannerId: String
    /// Administrator HTML limited to inline text tags and links.
    public var message: String
    /// A persistable banner cannot be dismissed.
    public var persistable: Bool

    public init(bannerId: String, message: String, persistable: Bool) {
        self.bannerId = bannerId
        self.message = message
        self.persistable = persistable
    }
}
