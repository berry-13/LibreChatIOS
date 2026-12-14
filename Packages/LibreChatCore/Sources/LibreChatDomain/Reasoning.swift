import Foundation

/// The request parameters a one-turn thinking level can set, in the order
/// LibreChat resolves them.
public enum ReasoningKey: String, Codable, CaseIterable, Hashable, Sendable {
    case reasoningEffort = "reasoning_effort"
    case effort
    case thinkingLevel
    case thinkingBudget

    /// The values LibreChat's `reasoningOverrideSchema` accepts for an enum key.
    /// The empty string is the provider's own default ("Auto").
    public var acceptedLevels: Set<String>? {
        switch self {
        case .reasoningEffort: ["", "none", "minimal", "low", "medium", "high", "xhigh", "max"]
        case .effort: ["", "low", "medium", "high", "xhigh", "max"]
        case .thinkingLevel: ["", "minimal", "low", "medium", "high", "xhigh"]
        case .thinkingBudget: nil
        }
    }

    /// Keys whose level also turns thinking on.
    public var turnsThinkingOn: Bool { self != .reasoningEffort }
}

/// The thinking level picked for one turn, sent as `reasoningOverride` and
/// echoed back on the user message so later turns on that branch inherit it.
public struct ReasoningOverride: Codable, Equatable, Hashable, Sendable {
    public enum Value: Equatable, Hashable, Sendable {
        case level(String)
        case budget(Int)
    }

    public let key: ReasoningKey
    public let value: Value

    /// Nil when LibreChat's schema would refuse the pair.
    public init?(key: ReasoningKey, value: Value) {
        switch (value, key.acceptedLevels) {
        case let (.level(level), levels?) where levels.contains(level):
            break
        case let (.budget(budget), nil) where budget >= -1:
            break
        default:
            return nil
        }
        self.key = key
        self.value = value
    }

    private enum CodingKeys: String, CodingKey { case key, value }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let key = try container.decode(ReasoningKey.self, forKey: .key)
        let value: Value = if key == .thinkingBudget {
            .budget(try container.decode(Int.self, forKey: .value))
        } else {
            .level(try container.decode(String.self, forKey: .value))
        }
        guard let parsed = ReasoningOverride(key: key, value: value) else {
            throw DecodingError.dataCorruptedError(
                forKey: .value,
                in: container,
                debugDescription: "Unsupported reasoning override value."
            )
        }
        self = parsed
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(key, forKey: .key)
        switch value {
        case let .level(level): try container.encode(level, forKey: .value)
        case let .budget(budget): try container.encode(budget, forKey: .value)
        }
    }
}
