import Foundation

/// A draft for one direct-edge graph. Untouched teams stay in the original
/// subagents object so editing a sibling never rewrites their wire format.
public struct SubagentGraph: Sendable {
    public static let memberLimit = 32
    public var name = ""
    public var type = ""
    public var detail = ""
    public var members: [String] = []
    public var entry = ""
    public var result = ""
    public var edges: [Edge] = []
    private var stored: [String: JSONValue] = [:]

    public struct Edge: Identifiable, Sendable {
        public let id = UUID()
        public var from: [String] = []
        public var to: [String] = []
        public var prompt = ""
        public var excludeResults = false
        private var stored: [String: JSONValue] = [:]

        public init() {}

        fileprivate init?(_ value: JSONValue) {
            guard let object = value.objectValue, object["edgeType"] == .string("direct") else { return nil }
            func ids(_ value: JSONValue?) -> [String]? {
                if let id = value?.stringValue { return [id] }
                guard let entries = value?.arrayValue, entries.allSatisfy({ $0.stringValue != nil }) else { return nil }
                return entries.compactMap(\.stringValue)
            }
            guard let sources = ids(object["from"]), let targets = ids(object["to"]) else { return nil }
            stored = object
            from = sources
            to = targets
            prompt = object["prompt"]?.stringValue ?? ""
            excludeResults = object["excludeResults"]?.boolValue == true
        }

        fileprivate var payload: JSONValue {
            var object = stored
            func endpoint(_ ids: [String]) -> JSONValue {
                ids.count == 1 ? .string(ids[0]) : .array(ids.map(JSONValue.string))
            }
            object["from"] = endpoint(from)
            object["to"] = endpoint(to)
            object["edgeType"] = .string("direct")
            object["prompt"] = prompt.isEmpty ? nil : .string(prompt)
            object["excludeResults"] = !prompt.isEmpty && excludeResults ? .bool(true) : nil
            return .object(object)
        }
    }

    public init() {}

    public init?(_ value: JSONValue) {
        guard let object = value.objectValue, let ids = object["agent_ids"]?.arrayValue,
              let links = object["edges"]?.arrayValue else { return nil }
        stored = object
        name = object["name"]?.stringValue ?? ""
        type = object["type"]?.stringValue ?? ""
        detail = object["description"]?.stringValue ?? ""
        members = ids.compactMap(\.stringValue)
        entry = object["entry_agent_id"]?.stringValue ?? ""
        result = object["result_agent_id"]?.stringValue ?? ""
        edges = links.compactMap(Edge.init)
        guard members.count == ids.count, edges.count == links.count else { return nil }
    }

    public var payload: JSONValue {
        var object = stored
        object["name"] = .string(name.trimmingCharacters(in: .whitespacesAndNewlines))
        object["type"] = .string(type.trimmingCharacters(in: .whitespacesAndNewlines))
        object["description"] = .string(detail.trimmingCharacters(in: .whitespacesAndNewlines))
        object["agent_ids"] = .array(members.map(JSONValue.string))
        object["entry_agent_id"] = .string(entry)
        object["result_agent_id"] = .string(result)
        object["edges"] = .array(edges.map(\.payload))
        return .object(object)
    }

    public mutating func add(_ id: String) {
        guard !members.contains(id), members.count < Self.memberLimit else { return }
        if members.isEmpty { entry = id; result = id }
        members.append(id)
    }

    public mutating func remove(_ id: String) {
        members.removeAll { $0 == id }
        edges.removeAll { $0.from.contains(id) || $0.to.contains(id) }
        if entry == id { entry = members.first ?? "" }
        if result == id { result = members.last ?? "" }
    }

    /// Mirrors the server's graphSubagentSchema. A single root, a single
    /// sink and a complete topological traversal also rule out disconnected teams.
    public var validationIssue: String? {
        guard [name, type, detail].allSatisfy({ !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty })
        else { return "Enter a name, type and description." }
        if type.trimmingCharacters(in: .whitespacesAndNewlines) == "self" {
            return "Choose a type other than self."
        }
        let ids = Set(members)
        let reserved = ["__start__", "__end__", "messages", "agentMessages", "subagentResult"]
        guard (1...Self.memberLimit).contains(ids.count), ids.count == members.count,
              ids.allSatisfy({ !$0.isEmpty && !reserved.contains($0) && !$0.contains("|") && !$0.contains(":") }),
              ids.contains(entry), ids.contains(result) else {
            return "Choose up to 32 distinct agents and select the entry and result."
        }
        var incoming: [String: Int] = [:]
        var outgoing: [String: Set<String>] = [:]
        for (index, edge) in edges.enumerated() {
            let label = "Connection \(index + 1)"
            let sources = Set(edge.from)
            let targets = Set(edge.to)
            guard !sources.isEmpty, !targets.isEmpty, sources.isSubset(of: ids), targets.isSubset(of: ids),
                  sources.count == edge.from.count, targets.count == edge.to.count,
                  sources.isDisjoint(with: targets) else { return "\(label) needs distinct sources and destinations." }
            if !edge.prompt.isEmpty && targets.count != 1 {
                return "\(label) needs a single destination for its prompt."
            }
            for target in targets {
                guard incoming[target] == nil else {
                    return "Combine all sources for the same destination into one connection."
                }
                incoming[target] = sources.count
            }
            for source in sources { outgoing[source, default: []].formUnion(targets) }
        }
        guard ids.subtracting(incoming.keys) == [entry], ids.subtracting(outgoing.keys) == [result] else {
            return "Only the entry can start the graph. Every other path must lead to the result."
        }
        if (incoming.values.contains { $0 > 1 } || outgoing.values.contains { $0.count > 1 }),
           edges.contains(where: { !$0.prompt.isEmpty && $0.to != [result] }) {
            return "In a branched graph, prompts can only lead to the result."
        }
        var ready = [entry]
        var visited = 0
        while let source = ready.popLast() {
            visited += 1
            for target in outgoing[source] ?? [] {
                incoming[target, default: 0] -= 1
                if incoming[target] == 0 { ready.append(target) }
            }
        }
        return visited == ids.count ? nil : "Remove cycles and connect every member to the entry."
    }
}

extension AgentOrchestration.Subagents {
    public var graphs: [JSONValue] { raw["graphs"]?.arrayValue ?? [] }

    public func graphsActive(in config: AgentOrchestrationConfig) -> Bool {
        if let explicit = raw["graphsEnabled"]?.boolValue { return explicit && config.graphsEnabled }
        return isEnabled && config.subagentsEnabled
    }

    public mutating func setGraphs(_ values: [JSONValue], active: Bool? = nil) {
        raw["graphs"] = .array(values)
        if let active { raw["graphsEnabled"] = .bool(active) }
        raw["enabled"] = .bool(isEnabled)
        raw["allowSelf"] = .bool(allowSelf)
        raw["agent_ids"] = .array(agentIds.map(JSONValue.string))
    }

    public func rosterIssue(limit: Int) -> String? {
        guard graphCount <= limit, agentIds.count <= limit else {
            return "This server allows up to \(limit) teams and \(limit) ordinary subagents."
        }
        var types = Set(agentIds)
        if allowSelf { types.insert("self") }
        var ids = Set(agentIds)
        for graph in graphs {
            guard let object = graph.objectValue, let type = object["type"]?.stringValue,
                  types.insert(type.trimmingCharacters(in: .whitespacesAndNewlines)).inserted else {
                return "Give each graph a unique type distinct from existing subagent targets."
            }
            ids.formUnion((object["agent_ids"]?.arrayValue ?? []).compactMap(\.stringValue))
        }
        return ids.count <= 50 ? nil : "Use at most 50 unique agents across the roster and all teams."
    }
}
