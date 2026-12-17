import Foundation

/// The flat values supported by the conversation parameter panel.
public enum ChatParameterValue: Codable, Hashable, Sendable {
    case text(String)
    case number(Double)
    case flag(Bool)
    case stops([String])

    public init(from decoder: Decoder) throws {
        let value = try decoder.singleValueContainer()
        if let text = try? value.decode(String.self) { self = .text(text) }
        else if let flag = try? value.decode(Bool.self) { self = .flag(flag) }
        else if let number = try? value.decode(Double.self) { self = .number(number) }
        else { self = .stops(try value.decode([String].self)) }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case let .text(value): try container.encode(value)
        case let .number(value): try container.encode(value)
        case let .flag(value): try container.encode(value)
        case let .stops(value): try container.encode(value)
        }
    }
}

public typealias ChatParameters = [String: ChatParameterValue]

extension ConversationTarget {
    /// Edits apply only while the same provider, model and spec are selected.
    public func hasSameParameterTarget(as other: ConversationTarget) -> Bool {
        endpoint == other.endpoint && endpointType == other.endpointType && model == other.model
            && spec == other.spec && agentID == other.agentID && assistantID == other.assistantID
    }
}

extension Conversation {
    /// An explicit reset omits the limit so the endpoint can supply its default.
    public var effectiveContextTokens: Double? {
        if let parameterEdits {
            if case let .number(limit) = parameterEdits["maxContextTokens"] { return limit }
            return nil
        }
        if case let .number(limit) = savedParameters?["maxContextTokens"] { return limit }
        return maxContextTokens
    }

    public var hasPendingParameters: Bool {
        parameterEdits != nil || (id.isLocalDraft && savedParameters != nil)
    }

    public mutating func discardParameterEdits() {
        parameterEdits = nil
        if id.isLocalDraft { savedParameters = nil }
    }
}
