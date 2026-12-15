import Foundation
import LibreChatDomain

/// The web's "Background execution" switch for a saved action: it opts the
/// action's operations into background dispatch through the agent's
/// `tool_options`.
public enum AgentActionBackground {
    static let actionDelimiter = "_action_"
    static let mcpDelimiter = "_mcp_"
    static let domainSeparator = "---"

    /// The agent's tools this action's switch covers (`ActionBackground`).
    /// The saved domain comes from the agent's `actions` entries; when two
    /// actions share it, only this spec's own operations count. Operations
    /// that already take a `run_in_background` parameter are left alone.
    public static func toolIds(for action: AgentAction, agentActions: [String], agentTools: [String]) -> [String] {
        var domain = ""
        var domainCounts: [String: Int] = [:]
        for entry in agentActions {
            guard let range = entry.range(of: actionDelimiter), range.lowerBound > entry.startIndex else { continue }
            let entryDomain = String(entry[..<range.lowerBound])
            domainCounts[entryDomain, default: 0] += 1
            if entry[range.upperBound...] == action.id { domain = entryDomain }
        }
        guard !domain.isEmpty else { return [] }

        let sharesDomain = (domainCounts[domain] ?? 0) > 1
        let suffix = actionDelimiter + domain
        let domainTools = agentTools.filter { $0.hasSuffix(suffix) }
        func operation(_ tool: String) -> String { String(tool.dropLast(suffix.count)) }

        let validation = LibreChatAgentActions.validate(action.rawSpec)
        guard let spec = validation.spec, let functions = try? LibreChatAgentActions.functions(from: spec) else {
            return sharesDomain ? [] : domainTools
        }
        var operationIds = Set<String>()
        var backgroundIds = Set<String>()
        for tool in functions.tools {
            guard let name = tool["function"]?["name"]?.string else { continue }
            operationIds.insert(name)
            let parameter = tool["function"]?["parameters"]?["properties"]?["run_in_background"]
            if parameter == nil || parameter == .null { backgroundIds.insert(name) }
        }
        let ownTools = domainTools.filter { operationIds.contains(operation($0)) }
        if ownTools.isEmpty { return sharesDomain ? [] : domainTools }
        return ownTools.filter { backgroundIds.contains(operation($0)) }
    }

    /// `normalizeActionToolName`: the encoded domain as runtime tool names spell it.
    static func normalized(_ tool: String) -> String {
        guard let action = tool.range(of: actionDelimiter) else { return tool }
        if let mcp = tool.range(of: mcpDelimiter), mcp.lowerBound >= action.lowerBound { return tool }
        guard let last = tool.range(of: actionDelimiter, options: .backwards) else { return tool }
        return String(tool[..<last.upperBound]) + tool[last.upperBound...].replacingOccurrences(of: domainSeparator, with: "_")
    }

    /// On when any covered tool is opted in; a normalized alias that says
    /// otherwise wins, as the server reads it.
    public static func isEnabled(_ toolIds: [String], options: [String: JSONValue]) -> Bool {
        toolIds.contains { tool in
            let alias = normalized(tool)
            if alias != tool, let value = options[alias]?.objectValue?["run_in_background"]?.boolValue {
                return value
            }
            return options[tool]?.objectValue?["run_in_background"]?.boolValue == true
        }
    }

    /// `withBooleanOption` for every covered tool and its alias: on sets the
    /// flag, off removes it and an entry left empty.
    public static func setting(_ enabled: Bool, for toolIds: [String], in options: [String: JSONValue]) -> [String: JSONValue] {
        var options = options
        for tool in toolIds {
            let alias = normalized(tool)
            for key in alias == tool ? [tool] : [tool, alias] {
                var entry = options[key]?.objectValue
                if enabled {
                    entry = (entry ?? [:]).merging(["run_in_background": .bool(true)]) { $1 }
                    options[key] = .object(entry ?? [:])
                } else if var current = entry {
                    current["run_in_background"] = nil
                    options[key] = current.isEmpty ? nil : .object(current)
                }
            }
        }
        return options
    }
}
