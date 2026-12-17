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
