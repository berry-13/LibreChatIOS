import Foundation

/// What may happen to an attached workspace without the reader: every change
/// asked (`ask`), file edits allowed (`acceptEdits`), or edits and commands
/// allowed (`fullAccess`). The web's `CODE_APPROVAL_MODES`, in its order.
public enum CodeApprovalMode: String, Codable, CaseIterable, Hashable, Sendable {
    case ask, acceptEdits, fullAccess

    public var label: String {
        switch self {
        case .ask: "Ask every time"
        case .acceptEdits: "Accept edits"
        case .fullAccess: "Full access"
        }
    }

    public var detail: String {
        switch self {
        case .ask: "Ask before editing files or running commands."
        case .acceptEdits: "Edit files without asking. Ask before running commands."
        case .fullAccess: "Edit files and run commands without asking."
        }
    }

    /// The permission each category runs under in this mode (`MODE_PERMISSIONS`).
    func permission(_ category: CodeEnvironmentPermissionCategory) -> CodeEnvironmentPermission {
        switch (self, category) {
        case (.ask, _): .ask
        case (.acceptEdits, .fileWrite): .allow
        case (.acceptEdits, .commandExecution): .ask
        case (.fullAccess, _): .allow
        }
    }
}

/// One attached machine a conversation chose, with the workspace on it.
public struct CodeWorkspaceSelection: Codable, Hashable, Sendable {
    public var environmentId: String
    public var workspaceId: String
    /// Saved agents this selection belongs to; nil serves every agent (legacy).
    public var agentIds: [String]?
    /// `source` or `isolated`; nil keeps the worker's automatic isolation.
    public var checkout: String?
    /// Other roots on this machine; `workspaceId` stays the default.
    public var additionalWorkspaceIds: [String]?

    public init(environmentId: String, workspaceId: String, agentIds: [String]? = nil, checkout: String? = nil, additionalWorkspaceIds: [String]? = nil) {
        self.environmentId = environmentId
        self.workspaceId = workspaceId
        self.agentIds = agentIds
        self.checkout = checkout
        self.additionalWorkspaceIds = additionalWorkspaceIds
    }
}

/// The code decision a conversation carries.
public struct ConversationCodeDecision: Codable, Hashable, Sendable {
    public var approvalMode: CodeApprovalMode?
    /// `attached` or `without_attached`; nil before a turn decided it.
    public var environmentMode: String?
    public var workspaces: [CodeWorkspaceSelection]?

    public init(approvalMode: CodeApprovalMode? = nil, environmentMode: String? = nil, workspaces: [CodeWorkspaceSelection]? = nil) {
        self.approvalMode = approvalMode
        self.environmentMode = environmentMode
        self.workspaces = workspaces
    }

    public var isWithoutAttached: Bool { environmentMode == "without_attached" }

    public var mode: CodeEnvironmentMode? { environmentMode.flatMap(CodeEnvironmentMode.init(rawValue:)) }
}

/// A machine the deployment publishes to clients (`TPublicCodeEnvironment`).
public struct PublicCodeEnvironment: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var name: String?
    /// `attached` (a worker the user paired) or `managed`.
    public var type: String
    public var isDefault: Bool?
    public var configSchema: CodeEnvironmentConfigSchema?
    public var settings: CodeEnvironmentSettings?

    public init(id: String, name: String? = nil, type: String, isDefault: Bool? = nil, configSchema: CodeEnvironmentConfigSchema? = nil, settings: CodeEnvironmentSettings? = nil) {
        self.id = id
        self.name = name
        self.type = type
        self.isDefault = isDefault
        self.configSchema = configSchema
        self.settings = settings
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, type, configSchema, settings
        case isDefault = "default"
    }

    public var isAttached: Bool { type == "attached" }
}

/// `endpoints.agents.statefulCodeSessions` as the server publishes it.
public struct CodeSessionsConfig: Codable, Hashable, Sendable {
    public var approvalsEnabled: Bool?
    public var approvalModes: [CodeApprovalMode]?
    public var allowEnvironmentSelection: Bool?
    public var environments: [PublicCodeEnvironment]?

    public init(approvalsEnabled: Bool? = nil, approvalModes: [CodeApprovalMode]? = nil, allowEnvironmentSelection: Bool? = nil, environments: [PublicCodeEnvironment]? = nil) {
        self.approvalsEnabled = approvalsEnabled
        self.approvalModes = approvalModes
        self.allowEnvironmentSelection = allowEnvironmentSelection
        self.environments = environments
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        approvalsEnabled = try container.decodeIfPresent(Bool.self, forKey: .approvalsEnabled)
        // A mode from a newer server is skipped, not fatal.
        approvalModes = try container.decodeIfPresent([String].self, forKey: .approvalModes)?
            .compactMap(CodeApprovalMode.init(rawValue:))
        allowEnvironmentSelection = try container.decodeIfPresent(Bool.self, forKey: .allowEnvironmentSelection)
        environments = try container.decodeIfPresent([PublicCodeEnvironment].self, forKey: .environments)
    }
}

/// One agent reduced to the fields code routing reads.
public struct CodeRoutingAgent: Hashable, Sendable {
    public struct Subagents: Hashable, Sendable {
        public var enabled: Bool?
        public var graphsEnabled: Bool?
        public var agentIds: [String]
        public var graphs: [[String]]

        public init(enabled: Bool? = nil, graphsEnabled: Bool? = nil, agentIds: [String] = [], graphs: [[String]] = []) {
            self.enabled = enabled
            self.graphsEnabled = graphsEnabled
            self.agentIds = agentIds
            self.graphs = graphs
        }
    }

    public var id: String
    public var name: String?
    public var statefulCodeSessions: Bool
    public var tools: [String]
    public var codeEnvironmentId: String?
    public var codeEnvironmentIds: [String]?
    /// The workspace the author chose on `codeEnvironmentId`, and others beside it.
    public var codeWorkspaceId: String?
    public var codeAdditionalWorkspaceIds: [String]?
    /// Agents named by handoff edges, either end.
    public var edgeAgentIds: [String]
    /// Agents run alongside it (`agent_ids`).
    public var agentIds: [String]
    public var subagents: Subagents?

    public init(
        id: String,
        name: String? = nil,
        statefulCodeSessions: Bool = false,
        tools: [String] = [],
        codeEnvironmentId: String? = nil,
        codeEnvironmentIds: [String]? = nil,
        codeWorkspaceId: String? = nil,
        codeAdditionalWorkspaceIds: [String]? = nil,
        edgeAgentIds: [String] = [],
        agentIds: [String] = [],
        subagents: Subagents? = nil
    ) {
        self.id = id
        self.name = name
        self.statefulCodeSessions = statefulCodeSessions
        self.tools = tools
        self.codeEnvironmentId = codeEnvironmentId
        self.codeEnvironmentIds = codeEnvironmentIds
        self.codeWorkspaceId = codeWorkspaceId
        self.codeAdditionalWorkspaceIds = codeAdditionalWorkspaceIds
        self.edgeAgentIds = edgeAgentIds
        self.agentIds = agentIds
        self.subagents = subagents
    }

    /// Runs code on a stateful machine.
    public var routesCode: Bool { statefulCodeSessions && tools.contains("execute_code") }
}

/// Agents reachable from a conversation's roots, and whether every linked one was found.
public struct ReachableCodeAgents: Hashable, Sendable {
    public var agents: [CodeRoutingAgent]
    public var complete: Bool

    public init(agents: [CodeRoutingAgent], complete: Bool) {
        self.agents = agents
        self.complete = complete
    }
}

/// What the composer shows and sends for the approval mode.
public struct CodeApprovalState: Hashable, Sendable {
    public var supported: Bool
    public var available: Bool
    public var modes: [CodeApprovalMode]
    public var selected: CodeApprovalMode?

    public init(supported: Bool = false, available: Bool = false, modes: [CodeApprovalMode] = [], selected: CodeApprovalMode? = nil) {
        self.supported = supported
        self.available = available
        self.modes = modes
        self.selected = selected
    }

    /// The mode a send carries (`resolveSubmittedCodeApprovalMode`): the chat's
    /// pick when policy offers it, else the gated fallback; a turn without an
    /// attached workspace carries `ask`.
    public func submitted(requested: CodeApprovalMode?, withoutAttached: Bool) -> CodeApprovalMode? {
        guard let selected else { return nil }
        if withoutAttached { return .ask }
        if let requested, modes.contains(requested) { return requested }
        return selected
    }
}

/// The web's approval derivation (`packages/chat/src/core/code/approval.ts`,
/// `routing.ts`, and the data provider's `getAllowedCodeApprovalModes`,
/// `resolveCodeEnvironmentSelection` and `resolveSubagents`).
public enum CodeApprovalRules {
    /// The modes one machine's policy permits (`getAllowedCodeApprovalModes`).
    /// Omitted configuration never grants unattended execution.
    public static func allowedModes(
        attached: Bool,
        allowedModes: [CodeApprovalMode]? = nil,
        configSchema: CodeEnvironmentConfigSchema?,
        settings: CodeEnvironmentSettings?
    ) -> [CodeApprovalMode] {
        let permitted = Set(allowedModes ?? [.ask])
        return CodeApprovalMode.allCases.filter { mode in
            guard permitted.contains(mode) else { return false }
            guard attached else { return true }
            for category in CodeEnvironmentPermissionCategory.allCases where mode.permission(category) == .allow {
                let field = configSchema?.permissions?[category]
                let configured = settings?.permission(category)
                let effective: CodeEnvironmentPermission = if let configured, field?.allowed.contains(configured) == true {
                    configured
                } else {
                    field?.default ?? .ask
                }
                if effective == .deny || field?.allowed.contains(.allow) != true { return false }
            }
            return true
        }
    }

    /// The machines an agent may choose among per chat (`getCodeEnvironmentChoiceIds`).
    public static func choiceIds(
        _ agent: CodeRoutingAgent,
        environments: [PublicCodeEnvironment]?,
        allowEnvironmentSelection: Bool?
    ) -> [String]? {
        let defaultEnvironment = defaultEnvironment(of: agent, in: environments)
        guard allowEnvironmentSelection == true,
              let listed = agent.codeEnvironmentIds, !listed.isEmpty,
              defaultEnvironment?.isAttached == true || (defaultEnvironment == nil && agent.codeEnvironmentId?.isEmpty == false)
        else { return nil }
        var ids: [String] = []
        for id in [agent.codeEnvironmentId ?? defaultEnvironment?.id].compactMap({ $0 }) + listed where !ids.contains(id) {
            ids.append(id)
        }
        return ids
    }

    /// The machine an agent runs on in this chat (`findExecutionEnvironment`),
    /// nil when its route is invalid or a choice is still to be made.
    public static func executionEnvironment(
        _ agent: CodeRoutingAgent,
        environments: [PublicCodeEnvironment]?,
        allowEnvironmentSelection: Bool?,
        selections: [CodeWorkspaceSelection]?,
        inheritedEnvironmentId: String? = nil
    ) -> PublicCodeEnvironment? {
        let defaultEnvironment = defaultEnvironment(of: agent, in: environments)
        let allowSelection = choiceIds(agent, environments: environments, allowEnvironmentSelection: allowEnvironmentSelection) != nil
        // A draft's machine for its parent is selected on submission, before the reader picks it.
        var routed = selections
        if let inheritedEnvironmentId, selections?.contains(where: { $0.environmentId == inheritedEnvironmentId }) != true {
            routed = (selections ?? []) + [CodeWorkspaceSelection(environmentId: inheritedEnvironmentId, workspaceId: "draft")]
        }
        guard let resolvedID = selectedEnvironment(
            agentId: agent.id,
            environmentId: agent.codeEnvironmentId ?? defaultEnvironment?.id,
            environmentIds: agent.codeEnvironmentIds,
            allowSelection: allowSelection,
            selections: routed,
            inheritedEnvironmentId: inheritedEnvironmentId
        ) else { return nil }
        let resolved = resolvedID.map { id in environments?.first { $0.id == id } } ?? defaultEnvironment
        return allowSelection && resolved?.isAttached != true ? nil : resolved
    }

    /// `resolveCodeEnvironmentSelection`: `.some(id)` for a valid route (the id
    /// itself may be nil), `nil` for an invalid one.
    static func selectedEnvironment(
        agentId: String,
        environmentId: String?,
        environmentIds: [String]?,
        allowSelection: Bool,
        selections: [CodeWorkspaceSelection]?,
        inheritedEnvironmentId: String? = nil
    ) -> String?? {
        guard let selections, !selections.isEmpty else { return .some(environmentId) }
        guard CodeWorkspaceRules.isValid(selections) else { return nil }
        let stableID = stripAgentIdSuffix(agentId)
        if let owned = selections.first(where: { $0.agentIds?.contains(stableID) == true }) {
            if owned.environmentId == environmentId { return .some(environmentId) }
            return allowSelection && environmentIds?.contains(owned.environmentId) == true ? .some(owned.environmentId) : nil
        }
        if let inheritedEnvironmentId,
           inheritedEnvironmentId == environmentId || (allowSelection && environmentIds?.contains(inheritedEnvironmentId) == true),
           selections.contains(where: { $0.environmentId == inheritedEnvironmentId }) {
            return .some(inheritedEnvironmentId)
        }
        guard allowSelection else { return .some(environmentId) }
        var allowed = Set(environmentIds ?? [])
        if let environmentId, !environmentId.isEmpty { allowed.insert(environmentId) }
        let matches = selections.filter { allowed.contains($0.environmentId) }
        if matches.contains(where: { $0.environmentId == environmentId }) { return .some(environmentId) }
        let legacy = matches.filter { $0.agentIds == nil }
        return legacy.count == 1 ? .some(legacy[0].environmentId) : nil
    }

    /// Agents reachable from the roots (`collectReachableAgents`): roots and
    /// the agents their handoff edges name, then every subagent, at any depth.
    public static func reachableAgents(
        roots: [CodeRoutingAgent?],
        expectedRootIds: [String?],
        lookup: [String: CodeRoutingAgent],
        capabilities: [String]?
    ) -> ReachableCodeAgents {
        let walk = traversal(roots: roots, expectedRootIds: expectedRootIds, lookup: lookup, capabilities: capabilities)
        return ReachableCodeAgents(agents: walk.agents, complete: walk.complete)
    }

    /// `collectAgentTraversal`: also which agents each one may spawn, and the
    /// roots (conversation agents and the agents they hand off to).
    static func traversal(
        roots: [CodeRoutingAgent?],
        expectedRootIds: [String?],
        lookup: [String: CodeRoutingAgent],
        capabilities: [String]?
    ) -> (agents: [CodeRoutingAgent], complete: Bool, spawns: [String: [String]], rootIds: [String]) {
        var rootMap: [String: CodeRoutingAgent] = [:]
        var rootAgents: [CodeRoutingAgent] = []
        for agent in roots.compactMap({ $0 }) where rootMap[agent.id] == nil {
            rootMap[agent.id] = agent
            rootAgents.append(agent)
        }
        var complete = expectedRootIds.allSatisfy { id in
            guard let id else { return true }
            return isEphemeralAgentId(id) || rootMap[id] != nil
        }
        var rootIds: [String] = rootAgents.map(\.id)
        var index = 0
        while index < rootAgents.count {
            for id in rootAgents[index].edgeAgentIds where !id.isEmpty && !rootIds.contains(id) {
                rootIds.append(id)
                if let linked = rootMap[id] ?? lookup[id] { rootAgents.append(linked) } else { complete = false }
            }
            index += 1
        }
        for id in roots.first??.agentIds ?? [] where !id.isEmpty && !rootIds.contains(id) {
            rootIds.append(id)
        }
        var pending: [(agent: CodeRoutingAgent, expand: Bool)] = []
        var requested: [String: Bool] = [:]
        func add(_ id: String, expand: Bool) {
            if let previous = requested[id], !expand || previous { return }
            requested[id] = expand
            if let agent = rootMap[id] ?? lookup[id] { pending.append((agent, expand)) } else { complete = false }
        }
        for id in rootIds { add(id, expand: true) }
        var seen = Set<String>()
        var expanded = Set<String>()
        var agents: [CodeRoutingAgent] = []
        var spawns: [String: [String]] = [:]
        var cursor = 0
        while cursor < pending.count {
            let (agent, expand) = pending[cursor]
            cursor += 1
            if seen.insert(agent.id).inserted { agents.append(agent) }
            guard expand, expanded.insert(agent.id).inserted else { continue }
            let subagents = resolvedSubagents(agent.subagents, capabilities: capabilities)
            var ids: [String] = []
            for id in subagents?.agentIds ?? [] where !id.isEmpty && id != agent.id {
                if !ids.contains(id) { ids.append(id) }
                add(id, expand: true)
            }
            for graph in subagents?.graphs ?? [] {
                for id in graph where !id.isEmpty && id != agent.id {
                    if !ids.contains(id) { ids.append(id) }
                    add(id, expand: false)
                }
            }
            spawns[agent.id] = ids
        }
        return (agents, complete, spawns, rootIds)
    }

    /// The whole derivation (`resolveCodeApprovalModes`).
    public static func state(
        isAgentsEndpoint: Bool,
        decision: ConversationCodeDecision?,
        config: CodeSessionsConfig?,
        reachable: ReachableCodeAgents,
        preferred: CodeApprovalMode?,
        environmentMode: CodeEnvironmentMode? = nil
    ) -> CodeApprovalState {
        let codeAgents = reachable.agents.filter(\.routesCode)
        let codeEnvironments = codeAgents.map {
            executionEnvironment($0, environments: config?.environments, allowEnvironmentSelection: config?.allowEnvironmentSelection, selections: decision?.workspaces)
        }
        // The composer passes the mode the workspace derivation resolved.
        let withoutAttached = (environmentMode ?? decision?.mode) == .withoutAttached
        let attached = withoutAttached ? [] : codeEnvironments.compactMap { $0 }.filter(\.isAttached)
        let supported = isAgentsEndpoint && config?.approvalsEnabled == true
        let available = supported && config?.approvalModes?.contains(.ask) == true && !attached.isEmpty
        var modes: [CodeApprovalMode] = []
        if available {
            let endpointModes = config?.approvalModes ?? []
            var allowed: Set<CodeApprovalMode> = endpointModes.contains(.ask) ? [.ask] : []
            var fullAccessAllowed = endpointModes.contains(.fullAccess) && reachable.complete && codeEnvironments.allSatisfy { $0 != nil }
            for environment in attached {
                let environmentModes = allowedModes(attached: true, allowedModes: CodeApprovalMode.allCases, configSchema: environment.configSchema, settings: environment.settings)
                if endpointModes.contains(.acceptEdits), environmentModes.contains(.acceptEdits) { allowed.insert(.acceptEdits) }
                fullAccessAllowed = fullAccessAllowed && environmentModes.contains(.fullAccess)
            }
            if fullAccessAllowed { allowed.insert(.fullAccess) }
            modes = CodeApprovalMode.allCases.filter(allowed.contains)
        }
        let requested = decision?.approvalMode ?? preferred ?? .ask
        let selected: CodeApprovalMode? = supported ? (available && modes.contains(requested) ? requested : .ask) : nil
        return CodeApprovalState(supported: supported, available: available, modes: modes, selected: selected)
    }

    private static func defaultEnvironment(of agent: CodeRoutingAgent, in environments: [PublicCodeEnvironment]?) -> PublicCodeEnvironment? {
        if let id = agent.codeEnvironmentId, !id.isEmpty { return environments?.first { $0.id == id } }
        return environments?.first { $0.isDefault == true }
    }

    /// `resolveSubagents`: the runtime projection of an agent's subagent settings.
    static func resolvedSubagents(_ config: CodeRoutingAgent.Subagents?, capabilities: [String]?) -> CodeRoutingAgent.Subagents? {
        guard var config else { return nil }
        let singles = config.enabled == true && (capabilities == nil || capabilities?.contains("subagents") == true)
        let graphCapability = config.graphsEnabled == nil ? "subagents" : "subagent_graphs"
        let graphs = (config.graphsEnabled ?? (config.enabled == true)) && (capabilities == nil || capabilities?.contains(graphCapability) == true)
        if !singles { config.agentIds = [] }
        if !graphs { config.graphs = [] }
        return config
    }

    /// Parallel actors run under `<saved id>____<n>`; ownership is recorded under the saved id.
    static func stripAgentIdSuffix(_ id: String) -> String {
        guard let range = id.range(of: "____", options: .backwards),
              !id[range.upperBound...].isEmpty,
              id[range.upperBound...].allSatisfy(\.isNumber) else { return id }
        return String(id[..<range.lowerBound])
    }

    static func isEphemeralAgentId(_ id: String) -> Bool {
        !id.hasPrefix("agent_")
    }
}
