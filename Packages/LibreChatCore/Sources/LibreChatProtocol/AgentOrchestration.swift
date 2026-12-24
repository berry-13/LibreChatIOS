import Foundation
import LibreChatDomain

/// The agent builder's collaboration and advanced settings: subagents,
/// handoffs, the deprecated sequential chain and the step limit, as the web's
/// Advanced panel and its subagents and handoffs dialogs edit them.
public struct AgentOrchestration: Equatable, Sendable {
    /// The web's `MAX_HANDOFFS`.
    public static let maxHandoffs = 10

    public var recursionLimit: Int?
    /// The deprecated sequential chain (`agent_ids`).
    public var chain: [String]
    public var subagents: Subagents
    public var handoffs: [Handoff]
    /// Direct edges this editor does not show, kept as they are.
    public var otherEdges: [JSONValue]
    /// What callers may change. Nil until the owner chooses, which allows both.
    public var allowParameterOverrides: Bool?
    public var allowCallerInstructions: Bool?
    /// `read` or `none`; nil until chosen. The memory tool overrides `read`.
    public var memoryAccess: String?
    public var hasMemoryTool = false

    public init(recursionLimit: Int? = nil, chain: [String] = [], subagents: Subagents = Subagents(), handoffs: [Handoff] = [], otherEdges: [JSONValue] = []) {
        self.recursionLimit = recursionLimit
        self.chain = chain
        self.subagents = subagents
        self.handoffs = handoffs
        self.otherEdges = otherEdges
    }

    /// Retain the complete configuration across independent roster and team edits.
    public struct Subagents: Equatable, Sendable {
        public var raw: [String: JSONValue]

        public init(raw: [String: JSONValue] = [:]) { self.raw = raw }

        public var isEnabled: Bool { raw["enabled"]?.boolValue == true }
        public var allowSelf: Bool { raw["allowSelf"]?.boolValue != false }
        public var shareFiles: Bool { raw["shareFiles"]?.boolValue == true }
        public var agentIds: [String] { (raw["agent_ids"]?.arrayValue ?? []).compactMap(\.stringValue) }
        public var graphCount: Int { raw["graphs"]?.arrayValue?.count ?? 0 }

        /// Turning it off keeps `enabled: false` and the roster, since the
        /// server ignores a missing field on update.
        public mutating func setEnabled(_ enabled: Bool, config: AgentOrchestrationConfig = .init()) {
            if config.graphsEnabled, graphCount > 0, raw["graphsEnabled"]?.boolValue == nil {
                raw["graphsEnabled"] = .bool(graphsActive(in: config))
            }
            raw["enabled"] = .bool(enabled)
            raw["allowSelf"] = .bool(allowSelf)
            raw["agent_ids"] = .array(agentIds.map(JSONValue.string))
        }

        public mutating func setAllowSelf(_ allow: Bool) {
            raw["enabled"] = .bool(true)
            raw["allowSelf"] = .bool(allow)
        }

        public mutating func setShareFiles(_ share: Bool) {
            raw["shareFiles"] = .bool(share)
        }

        public mutating func setAgentIds(_ ids: [String]) {
            raw["enabled"] = .bool(true)
            raw["allowSelf"] = .bool(allowSelf)
            raw["agent_ids"] = .array(ids.map(JSONValue.string))
        }

        /// Enabled with nothing it may start: no self, no agents and no graphs.
        public var hasNothingToSpawn: Bool {
            isEnabled && !allowSelf && agentIds.isEmpty && graphCount == 0
        }
    }

    /// One handoff edge from this agent. Fields this editor does not show
    /// stay on the edge.
    public struct Handoff: Equatable, Sendable, Identifiable {
        public let id: UUID
        public var raw: [String: JSONValue]

        public init(id: UUID = UUID(), raw: [String: JSONValue]) {
            self.id = id
            self.raw = raw
        }

        public init(source agentID: String, target: String) {
            self.init(raw: ["from": .string(agentID), "to": .string(target), "edgeType": .string("handoff")])
        }

        /// The destination; a fan-out edge names its first.
        public var target: String {
            get { raw["to"]?.stringValue ?? raw["to"]?.arrayValue?.first?.stringValue ?? "" }
            set { raw["to"] = .string(newValue) }
        }

        public var description: String {
            get { raw["description"]?.stringValue ?? "" }
            set { set("description", newValue) }
        }

        public var prompt: String {
            get { raw["prompt"]?.stringValue ?? "" }
            set { set("prompt", newValue) }
        }

        public var promptKey: String {
            get { raw["promptKey"]?.stringValue ?? "" }
            set { set("promptKey", newValue) }
        }

        /// An empty field is removed, as the web's inputs do.
        private mutating func set(_ key: String, _ value: String) {
            raw[key] = value.isEmpty ? nil : .string(value)
        }

        public static func ==(lhs: Handoff, rhs: Handoff) -> Bool { lhs.raw == rhs.raw }
    }

    /// The SDK's rule (`isHandoffEdge`): untyped, unconditional one-to-many
    /// edges default to direct.
    public static func isHandoffEdge(_ edge: [String: JSONValue]) -> Bool {
        func count(_ value: JSONValue?) -> Int { value?.arrayValue?.count ?? 1 }
        let edgeType = edge["edgeType"]?.stringValue
        let hasCondition = edge["condition"].map { $0 != .null } ?? false
        let defaultDirect = edgeType == nil && !hasCondition && count(edge["from"]) == 1 && count(edge["to"]) > 1
        return edgeType != "direct" && !defaultDirect
    }

    public static func from(agent value: JSONValue) -> AgentOrchestration {
        let object = value.objectValue ?? [:]
        var handoffs: [Handoff] = []
        var other: [JSONValue] = []
        for edge in object["edges"]?.arrayValue ?? [] {
            if let fields = edge.objectValue, isHandoffEdge(fields) {
                handoffs.append(Handoff(raw: fields))
            } else {
                other.append(edge)
            }
        }
        var result = AgentOrchestration(
            recursionLimit: object["recursion_limit"]?.intValue,
            chain: (object["agent_ids"]?.arrayValue ?? []).compactMap(\.stringValue),
            subagents: Subagents(raw: object["subagents"]?.objectValue ?? [:]),
            handoffs: handoffs,
            otherEdges: other
        )
        result.allowParameterOverrides = object["allow_parameter_overrides"]?.boolValue
        result.allowCallerInstructions = object["allow_caller_instructions"]?.boolValue
        result.memoryAccess = object["memory_access"]?.stringValue
        result.hasMemoryTool = (object["tools"]?.arrayValue ?? []).contains { $0.stringValue == "memory" }
        return result
    }

    /// The update body: only what changed since `original`. A cleared step
    /// limit is not sent, as the web's empty field is dropped before saving.
    public func changes(since original: AgentOrchestration) -> [String: JSONValue] {
        var body: [String: JSONValue] = [:]
        if recursionLimit != original.recursionLimit, let recursionLimit {
            body["recursion_limit"] = .number(Double(recursionLimit))
        }
        if chain != original.chain {
            body["agent_ids"] = .array(chain.map(JSONValue.string))
        }
        if subagents != original.subagents {
            body["subagents"] = .object(subagents.raw)
        }
        if handoffs != original.handoffs || otherEdges != original.otherEdges {
            body["edges"] = .array(otherEdges + handoffs.map { .object($0.raw) })
        }
        if allowParameterOverrides != original.allowParameterOverrides, let allowParameterOverrides {
            body["allow_parameter_overrides"] = .bool(allowParameterOverrides)
        }
        if allowCallerInstructions != original.allowCallerInstructions, let allowCallerInstructions {
            body["allow_caller_instructions"] = .bool(allowCallerInstructions)
        }
        if memoryAccess != original.memoryAccess, let memoryAccess {
            body["memory_access"] = .string(memoryAccess)
        }
        return body
    }
}

/// What the deployment allows the editor (`endpoints.agents`).
public struct AgentOrchestrationConfig: Equatable, Sendable {
    public var graphsEnabled = false
    public var subagentsEnabled: Bool
    public var maxSubagents: Int
    public var fileSharingEnabled: Bool
    public var memoryEnabled = false

    public init(subagentsEnabled: Bool = false, maxSubagents: Int = 10, fileSharingEnabled: Bool = false,
                graphsEnabled: Bool = false) {
        self.graphsEnabled = graphsEnabled
        self.subagentsEnabled = subagentsEnabled
        self.maxSubagents = maxSubagents
        self.fileSharingEnabled = fileSharingEnabled
    }

    public static func from(endpoints: JSONValue) -> AgentOrchestrationConfig {
        let agents = endpoints.objectValue?["agents"]?.objectValue ?? [:]
        let capabilities = (agents["capabilities"]?.arrayValue ?? []).compactMap(\.stringValue)
        var config = AgentOrchestrationConfig(
            subagentsEnabled: capabilities.contains("subagents"),
            maxSubagents: agents["maxSubagents"]?.intValue ?? 10,
            fileSharingEnabled: agents["fileSharing"]?.objectValue?["enabled"]?.boolValue == true,
            graphsEnabled: capabilities.contains("subagent_graphs")
        )
        config.memoryEnabled = capabilities.contains("memory")
        return config
    }
}

/// An agent the editor can name or pick: a saved agent or a model spec
/// offered as a handoff target.
public struct AgentReference: Equatable, Hashable, Sendable, Identifiable {
    public let id: String
    public let name: String

    public init(id: String, name: String) {
        self.id = id
        self.name = name
    }
}

public enum LibreChatAgentOrchestrationAPI {
    /// Model specs this deployment offers as handoff destinations.
    public static func handoffTargets() -> APIRequest<JSONValue> {
        APIRequest(path: "api/agents/handoff-targets", pathComponents: ["api", "agents", "handoff-targets"])
    }

    public static func handoffTargets(from value: JSONValue) -> [AgentReference] {
        (value.arrayValue ?? []).compactMap { entry in
            guard let object = entry.objectValue, let id = object["id"]?.stringValue, !id.isEmpty else { return nil }
            let name = object["name"]?.stringValue ?? ""
            return AgentReference(id: id, name: name.isEmpty ? id : name)
        }
    }

    public static func update(agentID: AgentID, body: [String: JSONValue]) throws -> APIRequest<JSONValue> {
        try APIRequest(
            method: .patch,
            path: "api/agents/\(agentID.rawValue)",
            pathComponents: ["api", "agents", agentID.rawValue],
            body: JSONValue.object(body)
        )
    }
}
