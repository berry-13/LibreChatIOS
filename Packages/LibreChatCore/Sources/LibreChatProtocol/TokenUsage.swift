import Foundation
import LibreChatDomain

/// Reads what a stored message contributes to the context meter, as the web's
/// `toEntry` and `hydrateSnapshots` read it. Lengths are UTF-16 units, as
/// JavaScript's `String.length` counts them.
public enum LibreChatTokenUsage {
    public static func messageUsage(
        isCreatedByUser: Bool,
        tokenCount: JSONValue?,
        metadata: JSONValue?,
        content: [JSONValue]?,
        text: String?,
        quotes: [String]?
    ) -> MessageTokenUsage {
        let metadata = metadata?.objectValue
        let summaryUsedTokens = normalizeTokenCount(number(metadata?["summaryUsedTokens"]))
        let count = normalizeTokenCount(number(tokenCount))
        let quoted = isCreatedByUser && !(quotes ?? []).isEmpty
        let bodyChars = messageChars(content: content, text: text)
        var estTokens = 0
        if quoted {
            estTokens = roundQuarter(bodyChars + (quotes ?? []).reduce(0) { $0 + $1.utf16.count })
        } else if count == 0 {
            estTokens = roundQuarter(bodyChars)
        }
        let tool = toolChars(content: content)
        return MessageTokenUsage(
            tokenCount: quoted ? 0 : count,
            estTokens: estTokens,
            estToolTokens: roundQuarter(tool.chars),
            estToolResultTokens: roundQuarter(tool.resultChars),
            usage: persistedUsage(metadata?["usage"]),
            summaryUsedTokens: summaryUsedTokens > 0 ? summaryUsedTokens : nil,
            snapshot: metadata?["contextUsage"].flatMap(snapshot(from:))
        )
    }

    /// `metadata.usage`, already in display units; cost only when it was saved.
    static func persistedUsage(_ value: JSONValue?) -> BranchUsage? {
        guard let object = value?.objectValue else { return nil }
        let cost = number(object["cost"]).flatMap { $0.isFinite && $0 >= 0 ? $0 : nil }
        return BranchUsage(
            input: normalizeTokenCount(number(object["input"])),
            output: normalizeTokenCount(number(object["output"])),
            cacheWrite: normalizeTokenCount(number(object["cacheWrite"])),
            cacheRead: normalizeTokenCount(number(object["cacheRead"])),
            cost: cost ?? 0,
            costKnown: cost != nil
        )
    }

    /// A `TContextUsageEvent`, persisted on `metadata.contextUsage` or streamed live.
    public static func snapshot(from value: JSONValue) -> ContextSnapshot? {
        guard let object = value.objectValue else { return nil }
        let raw = object["breakdown"]?.objectValue ?? [:]
        var breakdown = TokenBudgetBreakdown()
        breakdown.maxContextTokens = number(raw["maxContextTokens"])
        breakdown.instructionTokens = number(raw["instructionTokens"])
        breakdown.systemMessageTokens = number(raw["systemMessageTokens"])
        breakdown.dynamicInstructionTokens = number(raw["dynamicInstructionTokens"])
        breakdown.toolSchemaTokens = number(raw["toolSchemaTokens"])
        breakdown.summaryTokens = number(raw["summaryTokens"])
        breakdown.toolCount = number(raw["toolCount"])
        breakdown.messageCount = number(raw["messageCount"])
        breakdown.messageTokens = number(raw["messageTokens"])
        breakdown.availableForMessages = number(raw["availableForMessages"])
        breakdown.toolTokenCounts = numbers(raw["toolTokenCounts"])
        breakdown.deferredToolNames = raw["deferredToolNames"]?.arrayValue?.compactMap(\.stringValue)
        breakdown.toolMessageTokens = number(raw["toolMessageTokens"])
        breakdown.toolMessageTokenCounts = numbers(raw["toolMessageTokenCounts"])
        var snapshot = ContextSnapshot(breakdown: breakdown)
        snapshot.agentID = object["agentId"]?.stringValue
        snapshot.contextBudget = number(object["contextBudget"])
        snapshot.effectiveInstructionTokens = number(object["effectiveInstructionTokens"])
        snapshot.remainingContextTokens = number(object["remainingContextTokens"])
        snapshot.model = object["model"]?.stringValue
        snapshot.provider = object["provider"]?.stringValue
        snapshot.cacheRead = number(object["cacheRead"])
        snapshot.cacheWrite = number(object["cacheWrite"])
        snapshot.completedOutputTokens = number(object["completedOutputTokens"])
        snapshot.retainedToolTokens = number(object["retainedToolTokens"])
        return snapshot
    }

    // MARK: - Character counts

    /// Structured content when present, since the send path formats from it; else `text`.
    static func messageChars(content: [JSONValue]?, text: String?) -> Int {
        if let content, !content.isEmpty {
            return content.reduce(0) { $0 + partTextChars($1) }
        }
        return text?.utf16.count ?? 0
    }

    /// Reasoning and error parts are stripped before the next call, so they count 0.
    static func partTextChars(_ part: JSONValue) -> Int {
        guard let object = part.objectValue else { return 0 }
        let type = object["type"]?.stringValue
        if type == "think" || type == "error" { return 0 }
        if type == "tool_call" {
            guard let call = object["tool_call"]?.objectValue else { return 0 }
            let lengths = toolCallLengths(call)
            return (call["name"]?.stringValue?.utf16.count ?? 0) + lengths.args + lengths.output
        }
        switch object["text"] {
        case let .string(text)?:
            return text.utf16.count
        case let .object(text)?:
            return text["value"]?.stringValue?.utf16.count ?? 0
        default:
            return 0
        }
    }

    /// Stored argument and output lengths; a preview carries the full ones.
    static func toolCallLengths(_ call: [String: JSONValue]) -> (args: Int, output: Int) {
        var args = 0
        if case let .number(length)? = call["argsLength"] {
            args = jsLength(length)
        } else if case let .string(value)? = call["args"] {
            args = value.utf16.count
        } else if let value = call["args"], value != .null {
            args = OpenAPIValue(value).jsonText.utf16.count
        }
        var output = 0
        if case let .number(length)? = call["outputLength"] {
            output = jsLength(length)
        } else if case let .string(value)? = call["output"] {
            output = value.utf16.count
        }
        return (args, output)
    }

    static func toolChars(content: [JSONValue]?) -> (chars: Int, resultChars: Int) {
        var chars = 0
        var resultChars = 0
        for part in content ?? [] {
            guard let object = part.objectValue, object["type"]?.stringValue == "tool_call",
                  let call = object["tool_call"]?.objectValue
            else { continue }
            chars += call["name"]?.stringValue?.utf16.count ?? 0
            let lengths = toolCallLengths(call)
            // A present but null `args` is the four characters of "null".
            chars += call.keys.contains("args") && call["args"] == .null ? 4 : lengths.args
            chars += lengths.output
            resultChars += lengths.output
        }
        return (chars, resultChars)
    }

    // MARK: - Helpers

    /// `Math.round(chars / 4)`.
    static func roundQuarter(_ chars: Int) -> Int {
        Int((Double(chars) / 4).rounded(.toNearestOrAwayFromZero))
    }

    /// A stored numeric length used as the web adds it, bounded so a hostile
    /// value cannot trap the conversion or overflow the character sums.
    private static func jsLength(_ value: Double) -> Int {
        guard value.isFinite else { return 0 }
        let bound = Double(tokenCountCeiling)
        return Int(min(max(value.rounded(.towardZero), -bound), bound))
    }

    static func number(_ value: JSONValue?) -> Double? {
        if case let .number(number)? = value { return number }
        return nil
    }

    private static func numbers(_ value: JSONValue?) -> [String: Double]? {
        guard let object = value?.objectValue else { return nil }
        return object.compactMapValues { number($0) }
    }
}
