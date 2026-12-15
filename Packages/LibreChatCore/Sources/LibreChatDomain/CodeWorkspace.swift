import Foundation

/// Whether a chat's turns run on an attached machine (`CODE_ENVIRONMENT_MODES`).
public enum CodeEnvironmentMode: String, Codable, Hashable, Sendable {
    case attached
    case withoutAttached = "without_attached"
}

/// One root a worker registered, without its path (`CodeWorkspaceDescriptor`).
public struct CodeWorkspaceDescriptor: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var name: String?
    /// Isolation modes the worker manages beneath this root (`git_worktree`).
    public var workspaceInstances: [String]?
    /// Scopes the worker routes inside this root (`git_linked_worktree`).
    public var workspaceScopes: [String]?
    /// The repository the registered checkout reports.
    public var environment: Source?

    public struct Source: Codable, Hashable, Sendable {
        public var repo: String?
        public var ref: String?

        public init(repo: String? = nil, ref: String? = nil) {
            self.repo = repo
            self.ref = ref
        }
    }

    public init(id: String, name: String? = nil, workspaceInstances: [String]? = nil, workspaceScopes: [String]? = nil, environment: Source? = nil) {
        self.id = id
        self.name = name
        self.workspaceInstances = workspaceInstances
        self.workspaceScopes = workspaceScopes
        self.environment = environment
    }

    public var displayName: String {
        if let name, !name.isEmpty { return name }
        return id
    }

    public var supportsWorktree: Bool { workspaceInstances?.contains("git_worktree") == true }
}

/// How the worker checks out a chosen workspace (the web's `checkoutModes`).
/// `auto` sends no override and leaves it to the worker's policy.
public enum CodeCheckoutMode: String, CaseIterable, Hashable, Sendable, Identifiable {
    case auto, isolated, source

    public var id: String { rawValue }

    public init(_ checkout: String?) {
        self = checkout.flatMap(Self.init(rawValue:)) ?? .auto
    }

    /// The value a selection carries; nil for `auto`.
    public var checkout: String? { self == .auto ? nil : rawValue }

    public var title: String {
        switch self {
        case .auto: "Auto"
        case .isolated: "Isolated worktree"
        case .source: "Registered checkout"
        }
    }

    public var info: String {
        switch self {
        case .auto: "The worker picks how to check out"
        case .isolated: "Own Git worktree; uncommitted changes aren't copied"
        case .source: "The machine's checkout, shared with other chats"
        }
    }

    public var systemImage: String {
        switch self {
        case .auto: "wand.and.stars"
        case .isolated: "arrow.triangle.branch"
        case .source: "folder"
        }
    }

    /// The modes a workspace offers: isolation only where the worker makes
    /// worktrees, and `auto` only where an override can be cleared.
    public static func options(for workspace: CodeWorkspaceDescriptor, includeAuto: Bool) -> [CodeCheckoutMode] {
        allCases.filter { mode in
            switch mode {
            case .auto: includeAuto
            case .isolated: workspace.supportsWorktree
            case .source: true
            }
        }
    }
}

/// What the composer's workspace control says (`CodeWorkspaceState`).
public enum CodeWorkspaceState: String, Hashable, Sendable {
    case notRequired, withoutAttached, loading, choose, relocatable, ready, missing, unavailable, unsupported
}

/// The decision protocols the deployment advertises in its startup config.
public struct CodeWorkspaceProtocol: Hashable, Sendable {
    public var supportsEnvironmentDecisions: Bool
    public var supportsEnvironmentMoves: Bool
    public var supportsEnvironmentTransitions: Bool
    public var supportsWorkspaceRecovery: Bool
    public var supportsWorkspaceInheritance: Bool

    /// `resolveCodeWorkspaceProtocol`: attach and detach are advertised beside
    /// the move, and recovery only beside a move this client understands.
    public init(decisionVersion: Int? = nil, moveVersion: Int? = nil, transitionVersion: Int? = nil, recoveryVersion: Int? = nil, inheritanceVersion: Int? = nil) {
        supportsEnvironmentDecisions = decisionVersion == 1
        supportsEnvironmentMoves = moveVersion == 1
        supportsEnvironmentTransitions = supportsEnvironmentDecisions && transitionVersion == 2
        supportsWorkspaceRecovery = supportsEnvironmentMoves && recoveryVersion == 1
        supportsWorkspaceInheritance = inheritanceVersion == 1
    }
}

/// One machine's status query as the derivation reads it.
public struct CodeEnvironmentStatusSnapshot: Hashable, Sendable {
    public var status: CodeEnvironmentStatus?
    public var isLoading: Bool
    public var isError: Bool

    public init(status: CodeEnvironmentStatus? = nil, isLoading: Bool = false, isError: Bool = false) {
        self.status = status
        self.isLoading = isLoading
        self.isError = isError
    }
}

/// An agent or machine named in the control.
public struct CodeNamedRef: Hashable, Sendable {
    public var id: String
    public var name: String?

    public init(id: String, name: String? = nil) {
        self.id = id
        self.name = name
    }
}

/// One machine the chat's agents run code on, and what can be chosen there.
public struct CodeWorkspaceEnvironmentResult: Hashable, Sendable, Identifiable {
    public var environment: PublicCodeEnvironment
    /// Coding agents whose execution requires this machine, subagents included.
    public var requiredBy: [CodeNamedRef]?
    /// Selectable agents whose binding an explicit move of this target keeps.
    public var selectionOwners: [String]?
    public var state: CodeWorkspaceState
    public var workspaces: [CodeWorkspaceDescriptor]
    public var selected: CodeWorkspaceSelection?

    public var id: String { environment.id }
}

/// An explicit change of a saved chat's sealed decision (`CodeWorkspaceTransition`):
/// `move` onto the machines its agents now use, `attach` a chat that ran
/// without one, or `detach` to continue as ordinary chat.
public struct CodeWorkspaceTransition: Hashable, Sendable {
    public enum Kind: String, Hashable, Sendable { case move, attach, detach }

    public var kind: Kind
    public var conversationId: String
    /// The stored selections this replaces, exactly as the chat holds them.
    public var from: [CodeWorkspaceSelection]
    /// Machines the decision covered that the agents no longer use.
    public var previous: [CodeNamedRef]
    /// Selections the agents still use; a move carries them over unchanged.
    public var retained: [CodeWorkspaceSelection]
    /// Machines needing a new selection, including those whose workspace disappeared.
    public var targets: [CodeWorkspaceEnvironmentResult]
    public var detachable: Bool
}

extension CodeWorkspaceTransition {
    /// Whether the transition confirms a decision that still names a
    /// workspace; an empty target set is the detach, offered on its own.
    public var offersMove: Bool {
        kind != .detach && (!targets.isEmpty || !retained.isEmpty)
    }

    /// `describeTransition`: the confirm action's label and its explanation.
    public var text: (label: String, info: String) {
        if kind == .detach {
            return ("Continue without workspace", "Keep chatting without files or commands on the attached machine.")
        }
        if targets.contains(where: { $0.state == .missing }) {
            return ("Recover workspace", "A workspace saved with this chat is no longer registered. Choose an available workspace for each environment below to continue this chat. Chat history is kept, but previous workspace files are not restored or copied.")
        }
        let targetNames = targets.map { $0.environment.name ?? $0.environment.id }.joined(separator: ", ")
        if kind == .attach {
            return (
                targets.count == 1 ? "Attach \(targetNames)" : "Attach workspace",
                "This chat runs without a workspace. Attach one to work with files and commands. Earlier messages stay, and no files are copied."
            )
        }
        let previousNames = previous.map { $0.name ?? $0.id }.joined(separator: ", ")
        let info: String
        if targets.isEmpty && previousNames.isEmpty {
            // Nothing to move onto and nothing the agents dropped: the machine itself is the problem.
            info = "This chat's workspace is unavailable. Reconnect the machine, or continue without a workspace."
        } else if targets.isEmpty {
            info = "This chat's agent no longer uses \(previousNames). Move the chat to continue without it."
        } else if previousNames.isEmpty {
            info = "This chat's agent now also uses \(targetNames). Choose a workspace there to continue."
        } else {
            info = "This chat used \(previousNames), but its agent now uses \(targetNames). Files from earlier turns stay on the previous machine."
        }
        return (targets.count == 1 ? "Move chat to \(targetNames)" : "Move chat", info)
    }
}

/// The code decision fields a send carries.
public struct CodeWorkspaceSubmission: Codable, Hashable, Sendable {
    public var mode: CodeEnvironmentMode?
    public var workspaces: [CodeWorkspaceSelection]?

    public init(mode: CodeEnvironmentMode? = nil, workspaces: [CodeWorkspaceSelection]? = nil) {
        self.mode = mode
        self.workspaces = workspaces
    }
}

/// An agent that may choose among machines in this chat.
public struct CodeMachineChoiceOwner: Hashable, Sendable {
    public var agentId: String
    public var environmentIds: [String]
}

/// Everything the composer's workspace derivation reads (`CodeWorkspaceInputs`).
public struct CodeWorkspaceInputs: Sendable {
    /// Nil or `new` for a chat the server has not saved.
    public var conversationId: String?
    public var isAgentsConversation: Bool
    public var decision: ConversationCodeDecision?
    public var agentId: String?
    public var addedAgentId: String?
    public var primaryAgent: CodeRoutingAgent?
    public var addedAgent: CodeRoutingAgent?
    /// Every other agent fetched for the graph, by id.
    public var agents: [String: CodeRoutingAgent]
    public var config: CodeSessionsConfig?
    public var protocolSupport: CodeWorkspaceProtocol
    public var canRunCode: Bool
    public var capabilities: [String]?
    public var configurationLoaded: Bool
    public var recoveryPending: Bool
    public var replacingDecision: Bool
    public var statuses: [String: CodeEnvironmentStatusSnapshot]
    /// Remembered workspaces, keyed by `CodeWorkspaceRules.preferenceKey`.
    public var preferredWorkspaces: [String: String]

    public init(
        conversationId: String?,
        isAgentsConversation: Bool,
        decision: ConversationCodeDecision? = nil,
        agentId: String? = nil,
        addedAgentId: String? = nil,
        primaryAgent: CodeRoutingAgent? = nil,
        addedAgent: CodeRoutingAgent? = nil,
        agents: [String: CodeRoutingAgent] = [:],
        config: CodeSessionsConfig? = nil,
        protocolSupport: CodeWorkspaceProtocol = CodeWorkspaceProtocol(),
        canRunCode: Bool = true,
        capabilities: [String]? = nil,
        configurationLoaded: Bool = true,
        recoveryPending: Bool = false,
        replacingDecision: Bool = false,
        statuses: [String: CodeEnvironmentStatusSnapshot] = [:],
        preferredWorkspaces: [String: String] = [:]
    ) {
        self.conversationId = conversationId
        self.isAgentsConversation = isAgentsConversation
        self.decision = decision
        self.agentId = agentId
        self.addedAgentId = addedAgentId
        self.primaryAgent = primaryAgent
        self.addedAgent = addedAgent
        self.agents = agents
        self.config = config
        self.protocolSupport = protocolSupport
        self.canRunCode = canRunCode
        self.capabilities = capabilities
        self.configurationLoaded = configurationLoaded
        self.recoveryPending = recoveryPending
        self.replacingDecision = replacingDecision
        self.statuses = statuses
        self.preferredWorkspaces = preferredWorkspaces
    }
}

/// The derivation's result (`CodeWorkspaceDerivation`).
public struct CodeWorkspaceDerivation: Sendable {
    public var required: Bool
    public var supportsEnvironmentDecisions: Bool
    public var locked: Bool
    public var mode: CodeEnvironmentMode?
    public var state: CodeWorkspaceState
    public var canSubmit: Bool
    public var visible: Bool
    public var environments: [CodeWorkspaceEnvironmentResult]
    public var machineOptions: [PublicCodeEnvironment]?
    public var machineOptionGroups: [[String]]?
    public var machineChoiceOwners: [CodeMachineChoiceOwner]?
    public var fixedMachineIds: [String]
    public var transition: CodeWorkspaceTransition?
    /// A sealed attached decision whose additional workspaces may still change.
    public var additionalWorkspaceDecision: (conversationId: String, from: [CodeWorkspaceSelection])?
    public var selections: [CodeWorkspaceSelection]?
    /// Root agents whose remembered workspace a selection on each machine updates.
    public var preferenceAgentIds: [String: Set<String>]

    fileprivate var context: CodeWorkspaceRules.SelectionContext
    fileprivate var submissionContext: CodeWorkspaceRules.SubmissionContext

    /// Every machine resolved to one workspace, or nil when the picks do not cover the graph.
    public func resolveSelections(_ selections: [CodeWorkspaceSelection]?) -> [CodeWorkspaceSelection]? {
        CodeWorkspaceRules.resolveSelections(context, selections)
    }

    /// The decision a send carries, or nil when it may not be sent yet.
    public func resolveSubmission(_ selections: [CodeWorkspaceSelection]?, mode: CodeEnvironmentMode? = nil) -> CodeWorkspaceSubmission? {
        CodeWorkspaceRules.resolveSubmission(submissionContext, context, selections, mode: mode)
    }
}

/// The web's workspace derivation (`packages/chat/src/core/code/workspace.ts`,
/// `routing.ts`, and the data provider's `code/workspace.ts`).
public enum CodeWorkspaceRules {
    /// The key a remembered workspace is stored under for one agent on one machine.
    public static func preferenceKey(environmentId: String, agentId: String) -> String {
        "\(agentId)\u{1F}\(environmentId)"
    }

    // MARK: Selections

    /// `isCodeWorkspaceSelections`: one selection per machine, each agent owned once.
    static func isValid(_ selections: [CodeWorkspaceSelection]) -> Bool {
        var environmentIds = Set<String>()
        var agentIds = Set<String>()
        for selection in selections {
            guard !selection.environmentId.isEmpty, !selection.workspaceId.isEmpty,
                  environmentIds.insert(selection.environmentId).inserted,
                  selection.checkout == nil || selection.checkout == "source" || selection.checkout == "isolated"
            else { return false }
            if let additional = selection.additionalWorkspaceIds {
                guard !additional.isEmpty, Set(additional).count == additional.count,
                      !additional.contains(selection.workspaceId), !additional.contains("") else { return false }
            }
            if let owners = selection.agentIds {
                guard !owners.isEmpty else { return false }
                for id in owners {
                    guard !id.isEmpty, agentIds.insert(id).inserted else { return false }
                }
            }
        }
        return true
    }

    /// Explicit isolation never falls back to shared files (`isCodeWorkspaceCheckoutAvailable`).
    static func isCheckoutAvailable(_ checkout: String?, workspace: CodeWorkspaceDescriptor?, allowSelection: Bool) -> Bool {
        guard let checkout else { return true }
        guard allowSelection, let workspace else { return false }
        return checkout == "source" || workspace.workspaceInstances?.contains("git_worktree") == true
    }

    // MARK: Routing

    /// One agent reduced to what machine inheritance reads (`CodeWorkspaceRoutingAgent`).
    struct RoutingNode {
        var id: String
        var routesCode: Bool
        var environmentId: String?
        var environmentIds: [String]?
        var allowSelection: Bool
        var subagentIds: [String]
    }

    static func defaultEnvironmentId(_ agent: CodeRoutingAgent, _ environments: [PublicCodeEnvironment]?) -> String? {
        agent.codeEnvironmentId ?? environments?.first { $0.isDefault == true }?.id
    }

    /// `findCodeWorkspaceDiscoveryEnvironment`: may expose an authorized
    /// recovery target after a default disappears; never admits execution.
    static func discoveryEnvironment(
        _ agent: CodeRoutingAgent,
        environments: [PublicCodeEnvironment]?,
        allowEnvironmentSelection: Bool?,
        selections: [CodeWorkspaceSelection]?,
        inheritedEnvironmentId: String?
    ) -> PublicCodeEnvironment? {
        CodeApprovalRules.executionEnvironment(agent, environments: environments, allowEnvironmentSelection: allowEnvironmentSelection, selections: selections, inheritedEnvironmentId: inheritedEnvironmentId)
            ?? CodeApprovalRules.executionEnvironment(agent, environments: environments, allowEnvironmentSelection: nil, selections: nil)
            ?? environments?.first { environment in
                environment.isAttached && CodeApprovalRules.choiceIds(agent, environments: environments, allowEnvironmentSelection: allowEnvironmentSelection)?.contains(environment.id) == true
            }
    }

    /// `resolveReachableCodeWorkspaceInheritance`: the composer's mirror of the
    /// server's subagent machine inheritance. A draft (`draft`) will also select
    /// each root's machine on submission.
    static func reachableInheritance(
        roots: [CodeRoutingAgent?],
        lookup: [String: CodeRoutingAgent],
        environments: [PublicCodeEnvironment]?,
        allowEnvironmentSelection: Bool?,
        selections: [CodeWorkspaceSelection]?,
        draft: Bool,
        capabilities: [String]?
    ) -> [String: String] {
        if !draft && selections?.isEmpty != false { return [:] }
        let walk = CodeApprovalRules.traversal(roots: roots, expectedRootIds: [], lookup: lookup, capabilities: capabilities)
        var byId: [String: CodeRoutingAgent] = [:]
        var nodes: [String: RoutingNode] = [:]
        for agent in walk.agents {
            byId[agent.id] = agent
            nodes[agent.id] = RoutingNode(
                id: agent.id,
                routesCode: agent.routesCode,
                environmentId: defaultEnvironmentId(agent, environments),
                environmentIds: agent.codeEnvironmentIds,
                allowSelection: CodeApprovalRules.choiceIds(agent, environments: environments, allowEnvironmentSelection: allowEnvironmentSelection) != nil,
                subagentIds: walk.spawns[agent.id] ?? []
            )
        }
        let rootIds = walk.rootIds.filter { nodes[$0] != nil }
        var prospective = selections
        if draft {
            var planned = selections ?? []
            for id in rootIds {
                guard let root = byId[id], nodes[id]?.routesCode == true,
                      let environment = CodeApprovalRules.executionEnvironment(root, environments: environments, allowEnvironmentSelection: allowEnvironmentSelection, selections: selections),
                      environment.isAttached,
                      !planned.contains(where: { $0.environmentId == environment.id })
                else { continue }
                planned.append(CodeWorkspaceSelection(environmentId: environment.id, workspaceId: "draft"))
            }
            prospective = planned
        }
        return inheritance(selections: prospective, rootIds: rootIds, agents: nodes) { id in
            environments?.contains { $0.id == id && $0.isAttached } == true
        }
    }

    /// `resolveCodeWorkspaceInheritance`: subagents follow the machine every
    /// parent that can spawn them runs on, when the chat selected a workspace
    /// there, no selection names them, and they may use that machine.
    static func inheritance(
        selections: [CodeWorkspaceSelection]?,
        rootIds: [String],
        agents: [String: RoutingNode],
        isAttachedEnvironment: @escaping (String) -> Bool
    ) -> [String: String] {
        var inherited: [String: String] = [:]
        guard let selections, !selections.isEmpty, isValid(selections) else { return inherited }
        let selected = Set(selections.map(\.environmentId))
        let owned = Set(selections.flatMap { $0.agentIds ?? [] })
        var routes: [String: String?] = [:]

        func routeOf(_ agent: RoutingNode, _ parentRoute: String?) -> String? {
            guard agent.routesCode else { return parentRoute }
            let resolved = CodeApprovalRules.selectedEnvironment(
                agentId: agent.id,
                environmentId: agent.environmentId,
                environmentIds: agent.environmentIds,
                allowSelection: agent.allowSelection,
                selections: selections,
                inheritedEnvironmentId: inherited[agent.id]
            ) ?? nil
            guard let resolved, isAttachedEnvironment(resolved) else { return nil }
            return resolved
        }
        func inherits(_ agent: RoutingNode, _ candidate: String) -> Bool {
            agent.routesCode
                && candidate != agent.environmentId
                && !owned.contains(agent.id)
                && selected.contains(candidate)
                && (candidate == agent.environmentId || (agent.allowSelection && agent.environmentIds?.contains(candidate) == true))
                && isAttachedEnvironment(candidate)
        }
        func resolve(_ id: String, _ candidate: String?) {
            guard let agent = agents[id] else { return }
            if let candidate, inherits(agent, candidate) { inherited[id] = candidate }
            routes[id] = .some(routeOf(agent, candidate))
        }
        func route(_ id: String) -> String? { routes[id] ?? nil }
        func isRouted(_ id: String) -> Bool { routes.index(forKey: id) != nil }

        let roots = rootIds.filter { agents[$0] != nil }
        let rootSet = Set(roots)
        let (parents, order) = spawningParents(roots: roots, rootSet: rootSet, agents: agents)
        for id in roots { if let agent = agents[id] { routes[id] = .some(routeOf(agent, nil)) } }

        // A group follows the single machine every outside parent runs on when
        // that routes each member there too; otherwise members keep their own.
        func resolveGroup(_ members: [String]) {
            let group = Set(members)
            var outside = Set<String?>()
            for id in members {
                for parentId in parents[id] ?? [] where !group.contains(parentId) { outside.insert(route(parentId)) }
            }
            let candidate = outside.count == 1 ? outside.first! : nil
            members.forEach { resolve($0, candidate) }
            if candidate != nil, members.contains(where: { route($0) != candidate }) {
                for id in members {
                    inherited.removeValue(forKey: id)
                    resolve(id, nil)
                }
            }
        }

        var pending = order
        while !pending.isEmpty {
            let ready = pending.filter { (parents[$0] ?? []).allSatisfy(isRouted) }
            if !ready.isEmpty {
                for id in ready {
                    let candidates = Set((parents[id] ?? []).map(route))
                    resolve(id, candidates.count == 1 ? candidates.first! : nil)
                }
            } else {
                // Every remaining agent waits on another, so some spawn each other.
                let groups = settledSpawnGroups(pending: pending, parents: parents, isRouted: isRouted)
                for members in groups.isEmpty ? [pending] : groups { resolveGroup(members) }
            }
            pending = pending.filter { !isRouted($0) }
        }
        return inherited
    }

    /// Every agent that can spawn each reachable subagent: `parent → child`
    /// counts only when a spawn path reaches the parent without the child.
    private static func spawningParents(roots: [String], rootSet: Set<String>, agents: [String: RoutingNode]) -> ([String: Set<String>], [String]) {
        var parents: [String: Set<String>] = [:]
        var order: [String] = []
        for parentId in reachable(from: roots, agents: agents, avoiding: nil) {
            for childId in agents[parentId]?.subagentIds ?? [] {
                if rootSet.contains(childId) || agents[childId] == nil { continue }
                if !reachable(from: roots, agents: agents, avoiding: childId).contains(parentId) { continue }
                if parents[childId] == nil { order.append(childId) }
                parents[childId, default: []].insert(parentId)
            }
        }
        return (parents, order)
    }

    private static func reachable(from roots: [String], agents: [String: RoutingNode], avoiding avoid: String?) -> [String] {
        var visited = Set(roots)
        var queue = roots
        var index = 0
        while index < queue.count {
            for childId in agents[queue[index]]?.subagentIds ?? [] where childId != avoid && agents[childId] != nil && !visited.contains(childId) {
                visited.insert(childId)
                queue.append(childId)
            }
            index += 1
        }
        return queue
    }

    /// Groups of waiting agents that spawn each other, whose every parent
    /// outside the group already has a route.
    private static func settledSpawnGroups(pending: [String], parents: [String: Set<String>], isRouted: (String) -> Bool) -> [[String]] {
        let waiting = Set(pending)
        var ancestors: [String: Set<String>] = [:]
        for id in pending {
            var seen = Set<String>()
            var stack = Array(parents[id] ?? [])
            while let current = stack.popLast() {
                guard waiting.contains(current), seen.insert(current).inserted else { continue }
                stack.append(contentsOf: parents[current] ?? [])
            }
            ancestors[id] = seen
        }
        var grouped = Set<String>()
        var groups: [[String]] = []
        for id in pending where !grouped.contains(id) {
            let members = pending.filter { other in
                other == id || (ancestors[id]?.contains(other) == true && ancestors[other]?.contains(id) == true)
            }
            grouped.formUnion(members)
            let group = Set(members)
            let settled = members.allSatisfy { member in
                (parents[member] ?? []).allSatisfy { group.contains($0) || isRouted($0) }
            }
            if settled && (members.count > 1 || ancestors[id]?.contains(id) == true) { groups.append(members) }
        }
        return groups
    }

    // MARK: Derivation

    struct Metadata {
        var complete = true
        var defaults: [String: Set<String>] = [:]
        var preferenceAgentIds: [String: Set<String>] = [:]
        var requiredBy: [String: [CodeNamedRef]] = [:]
        var formerEnvironmentIds = Set<String>()
        var environments: [PublicCodeEnvironment] = []
    }

    /// `resolveCodeWorkspaceMetadata`: the attached machines the graph needs,
    /// who needs each, and the workspaces their authors chose.
    static func metadata(_ inputs: CodeWorkspaceInputs, reachableAgents: [CodeRoutingAgent], undecided: Bool) -> Metadata {
        let environments = inputs.config?.environments
        let allow = inputs.config?.allowEnvironmentSelection
        let selections = inputs.decision?.workspaces
        let inheritance = inputs.protocolSupport.supportsWorkspaceInheritance
            ? reachableInheritance(roots: [inputs.primaryAgent, inputs.addedAgent], lookup: inputs.agents, environments: environments, allowEnvironmentSelection: allow, selections: selections, draft: undecided, capabilities: inputs.capabilities)
            : [:]
        var result = Metadata()
        var unique: [String: PublicCodeEnvironment] = [:]
        var former = Set<String>()
        for agent in reachableAgents where agent.routesCode {
            let environment = discoveryEnvironment(agent, environments: environments, allowEnvironmentSelection: allow, selections: selections, inheritedEnvironmentId: inheritance[agent.id])
            // Discovery stays available while a draft is partial or a sealed route needs recovery.
            if environment == nil, agent.codeEnvironmentId?.isEmpty == false { result.complete = false }
            // A decision may still select the machine an inheriting subagent ran
            // on before it followed its parent: echoed, but never required.
            if inheritance[agent.id] != nil {
                let own = CodeApprovalRules.selectedEnvironment(
                    agentId: agent.id,
                    environmentId: defaultEnvironmentId(agent, environments),
                    environmentIds: agent.codeEnvironmentIds,
                    allowSelection: CodeApprovalRules.choiceIds(agent, environments: environments, allowEnvironmentSelection: allow) != nil,
                    selections: selections
                ) ?? nil
                if let own, !own.isEmpty, selections?.contains(where: { $0.environmentId == own }) == true { former.insert(own) }
            }
            guard let environment, environment.isAttached else { continue }
            unique[environment.id] = environment
            result.requiredBy[environment.id, default: []].append(CodeNamedRef(id: agent.id, name: agent.name))
            if agent.codeEnvironmentId == environment.id, let workspace = agent.codeWorkspaceId, !workspace.isEmpty {
                result.defaults[environment.id, default: []].insert(workspace)
            }
        }
        for (root, rootId) in [(inputs.primaryAgent, inputs.agentId), (inputs.addedAgent, inputs.addedAgentId)] {
            guard let root, let rootId, !rootId.isEmpty else { continue }
            let rootReachable = CodeApprovalRules.reachableAgents(roots: [root], expectedRootIds: [rootId], lookup: inputs.agents, capabilities: inputs.capabilities)
            for agent in rootReachable.agents where agent.routesCode {
                guard let environment = discoveryEnvironment(agent, environments: environments, allowEnvironmentSelection: allow, selections: selections, inheritedEnvironmentId: inheritance[agent.id]),
                      environment.isAttached else { continue }
                result.preferenceAgentIds[environment.id, default: []].insert(rootId)
            }
        }
        result.formerEnvironmentIds = former.filter { unique[$0] == nil }
        result.environments = unique.values.sorted { $0.id < $1.id }
        return result
    }

    struct Requirement {
        var configurationPending: Bool
        var metadataComplete: Bool
        var required: Bool
        var selectionMetadataComplete: Bool
    }

    /// `resolveCodeWorkspaceRequirement`: whether a send needs a workspace decision.
    static func requirement(_ inputs: CodeWorkspaceInputs, reachableComplete: Bool, metadata: Metadata) -> Requirement {
        let codeEnabled = inputs.canRunCode
            && inputs.capabilities?.contains("execute_code") == true
            && inputs.capabilities?.contains("stateful_code_sessions") == true
        let isAgents = inputs.isAgentsConversation
        let expectedRoot = inputs.agentId != nil || inputs.addedAgentId != nil
        let expectedSavedAgent = [inputs.agentId, inputs.addedAgentId].contains { id in
            guard let id else { return false }
            return !CodeApprovalRules.isEphemeralAgentId(id)
        }
        let configurationPending = inputs.canRunCode && isAgents && expectedSavedAgent && !inputs.configurationLoaded
        let metadataComplete = !isAgents || !expectedRoot || (reachableComplete && metadata.complete)
        let required = configurationPending || (codeEnabled && isAgents && (!metadataComplete || !metadata.environments.isEmpty))
        return Requirement(
            configurationPending: configurationPending,
            metadataComplete: metadataComplete,
            required: required,
            selectionMetadataComplete: !configurationPending && metadataComplete
        )
    }

    struct Environments {
        var results: [CodeWorkspaceEnvironmentResult]
        var machineChoiceOwners: [CodeMachineChoiceOwner]?
        var machineOptionGroups: [[String]]?
        var machineOptions: [PublicCodeEnvironment]?
        var fixedMachineIds: [String]
    }

    /// `resolveEnvironmentSelection`: a stored pick the worker still offers, or its sole workspace.
    static func environmentSelection(
        environment: PublicCodeEnvironment,
        status: CodeEnvironmentStatus?,
        workspaces: [CodeWorkspaceDescriptor],
        stored: CodeWorkspaceSelection?,
        hasStoredSelections: Bool
    ) -> CodeWorkspaceSelection? {
        guard status?.status == .ready, status?.environmentId == environment.id else { return nil }
        if var stored, workspaces.contains(where: { $0.id == stored.workspaceId }) {
            stored.environmentId = environment.id
            return stored
        }
        if !hasStoredSelections, workspaces.count == 1 {
            return CodeWorkspaceSelection(environmentId: environment.id, workspaceId: workspaces[0].id)
        }
        return nil
    }

    /// `resolveCodeWorkspaceEnvironments`: each needed machine's state and selection.
    static func environments(
        _ inputs: CodeWorkspaceInputs,
        metadata: Metadata,
        attachedEnvironmentIds: Set<String>,
        undecided: Bool,
        locked: Bool,
        required: Bool,
        reachableAgents: [CodeRoutingAgent]
    ) -> Environments {
        let config = inputs.config
        let supportsDecisions = inputs.protocolSupport.supportsEnvironmentDecisions
        let storedSelections = inputs.decision?.workspaces
        let hasForeignStoredSelection = storedSelections?.contains {
            !attachedEnvironmentIds.contains($0.environmentId) && !metadata.formerEnvironmentIds.contains($0.environmentId)
        } == true
        let machineChoiceOwners: [CodeMachineChoiceOwner]? = required && supportsDecisions && config?.allowEnvironmentSelection == true
            ? reachableAgents.compactMap { agent in
                guard agent.routesCode, let ids = CodeApprovalRules.choiceIds(agent, environments: config?.environments, allowEnvironmentSelection: true) else { return nil }
                return CodeMachineChoiceOwner(agentId: agent.id, environmentIds: ids)
            }
            : nil
        let machineOptionGroups = undecided ? machineChoiceOwners?.map(\.environmentIds) : nil
        var machineOptions: [PublicCodeEnvironment]?
        if let groups = machineOptionGroups, !groups.isEmpty {
            machineOptions = config?.environments?.filter { environment in
                environment.isAttached && groups.contains { $0.contains(environment.id) }
            }
        }
        let fixedMachineIds = reachableAgents.compactMap { agent -> String? in
            guard agent.routesCode,
                  CodeApprovalRules.choiceIds(agent, environments: config?.environments, allowEnvironmentSelection: config?.allowEnvironmentSelection) == nil,
                  let environment = CodeApprovalRules.executionEnvironment(agent, environments: config?.environments, allowEnvironmentSelection: nil, selections: nil),
                  environment.isAttached else { return nil }
            return environment.id
        }
        let isNewChat = inputs.conversationId == nil || inputs.conversationId == "new"
        let results = metadata.environments.map { environment -> CodeWorkspaceEnvironmentResult in
            let snapshot = inputs.statuses[environment.id]
            let workspaces = snapshot?.status?.status == .ready ? (snapshot?.status?.workspaces ?? []) : []
            var stored = storedSelections?.first { $0.environmentId == environment.id }
            var conflictingDefaults = false
            if stored == nil, undecided, !hasForeignStoredSelection {
                let defaults = metadata.defaults[environment.id] ?? []
                var preferred: String?
                if defaults.count == 1 {
                    preferred = defaults.first
                } else if defaults.isEmpty {
                    let owners = metadata.preferenceAgentIds[environment.id] ?? []
                    preferred = [inputs.agentId, inputs.addedAgentId].compactMap { $0 }.filter { owners.contains($0) }
                        .compactMap { inputs.preferredWorkspaces[preferenceKey(environmentId: environment.id, agentId: $0)] }
                        .first { id in workspaces.contains { $0.id == id } }
                }
                if let preferred, !preferred.isEmpty, !defaults.isEmpty || workspaces.contains(where: { $0.id == preferred }) {
                    var additional: [String]?
                    if isNewChat,
                       let primary = inputs.primaryAgent,
                       primary.codeEnvironmentId == environment.id,
                       primary.codeWorkspaceId == preferred,
                       environment.configSchema?.workspaces?.allowAdditionalWorkspaces == true {
                        additional = primary.codeAdditionalWorkspaceIds?.filter { id in
                            id != preferred && workspaces.contains { $0.id == id }
                        }
                    }
                    stored = CodeWorkspaceSelection(
                        environmentId: environment.id,
                        workspaceId: preferred,
                        additionalWorkspaceIds: additional?.isEmpty == false ? additional : nil
                    )
                }
                conflictingDefaults = defaults.count > 1
            }
            // A saved chat already holds the server's decision, so its sole
            // workspace is not a draft choice there.
            let selected = environmentSelection(
                environment: environment,
                status: snapshot?.status,
                workspaces: workspaces,
                stored: stored,
                hasStoredSelections: (locked && (supportsDecisions || storedSelections?.isEmpty == false))
                    || stored != nil
                    || conflictingDefaults
                    || hasForeignStoredSelection
            )
            var state = CodeWorkspaceState.choose
            if snapshot == nil || snapshot?.isLoading == true {
                state = .loading
            } else if snapshot?.isError == true || snapshot?.status?.status != .ready || snapshot?.status?.environmentId != environment.id {
                state = .unavailable
            } else if snapshot?.status?.workspaces == nil {
                state = .unsupported
            } else if let selected {
                state = isCheckoutAvailable(
                    selected.checkout,
                    workspace: workspaces.first { $0.id == selected.workspaceId },
                    allowSelection: environment.configSchema?.workspaces?.allowCheckoutSelection == true
                ) ? .ready : .unsupported
            } else if stored != nil {
                state = .missing
            } else if workspaces.isEmpty {
                state = .unavailable
            }
            let requiredBy = metadata.requiredBy[environment.id]
            return CodeWorkspaceEnvironmentResult(
                environment: environment,
                requiredBy: requiredBy,
                selectionOwners: requiredBy?.filter { owner in machineChoiceOwners?.contains { $0.agentId == owner.id } == true }.map(\.id),
                state: state,
                workspaces: workspaces,
                selected: selected
            )
        }
        return Environments(
            results: results,
            machineChoiceOwners: machineChoiceOwners,
            machineOptionGroups: machineOptionGroups,
            machineOptions: machineOptions,
            fixedMachineIds: fixedMachineIds
        )
    }

    struct SelectionContext: Sendable {
        var required: Bool
        var selectionMetadataComplete: Bool
        var attachedEnvironmentIds: Set<String>
        var formerEnvironmentIds: Set<String>
        var environmentResults: [CodeWorkspaceEnvironmentResult]
        var supportsWorkspaceInheritance: Bool
        var config: CodeSessionsConfig?
        var primaryAgent: CodeRoutingAgent?
        var addedAgent: CodeRoutingAgent?
        var agents: [String: CodeRoutingAgent]
        var reachableAgents: [CodeRoutingAgent]
        var capabilities: [String]?
    }

    /// `resolveCodeWorkspaceSelections`: never silently discards a machine the
    /// reader picked; every machine resolves or none does.
    static func resolveSelections(_ context: SelectionContext, _ selections: [CodeWorkspaceSelection]?) -> [CodeWorkspaceSelection]? {
        guard context.required, context.selectionMetadataComplete, isValid(selections ?? []) else { return nil }
        if selections?.contains(where: { !context.attachedEnvironmentIds.contains($0.environmentId) && !context.formerEnvironmentIds.contains($0.environmentId) }) == true {
            return nil
        }
        var resolved = selections?.filter { context.formerEnvironmentIds.contains($0.environmentId) } ?? []
        for result in context.environmentResults {
            let requested = selections?.first { $0.environmentId == result.environment.id }
            if let requested,
               ![.loading, .unavailable, .unsupported].contains(result.state),
               result.workspaces.contains(where: { descriptor in
                   descriptor.id == requested.workspaceId && isCheckoutAvailable(
                       requested.checkout,
                       workspace: descriptor,
                       allowSelection: result.environment.configSchema?.workspaces?.allowCheckoutSelection == true
                   )
               }) {
                resolved.append(CodeWorkspaceSelection(
                    environmentId: result.environment.id,
                    workspaceId: requested.workspaceId,
                    agentIds: requested.agentIds,
                    checkout: requested.checkout,
                    additionalWorkspaceIds: requested.additionalWorkspaceIds
                ))
                continue
            }
            if requested == nil, let selected = result.selected, result.state == .ready {
                resolved.append(selected)
                continue
            }
            return nil
        }
        let config = context.config
        if config?.allowEnvironmentSelection == true {
            let inheritance = context.supportsWorkspaceInheritance
                ? reachableInheritance(roots: [context.primaryAgent, context.addedAgent], lookup: context.agents, environments: config?.environments, allowEnvironmentSelection: true, selections: resolved, draft: false, capabilities: context.capabilities)
                : [:]
            let unrouted = context.reachableAgents.contains { agent in
                agent.routesCode
                    && CodeApprovalRules.choiceIds(agent, environments: config?.environments, allowEnvironmentSelection: true) != nil
                    && CodeApprovalRules.selectedEnvironment(
                        agentId: agent.id,
                        environmentId: defaultEnvironmentId(agent, config?.environments),
                        environmentIds: agent.codeEnvironmentIds,
                        allowSelection: true,
                        selections: resolved,
                        inheritedEnvironmentId: inheritance[agent.id]
                    ) == nil
            }
            if unrouted { return nil }
        }
        return resolved.sorted { $0.environmentId < $1.environmentId }
    }

    /// `inferCodeEnvironmentMode`. Suggestions are not consent: an existing
    /// chat starts without workspace access until the reader picks one.
    static func inferMode(decision: ConversationCodeDecision?, isNewChat: Bool, required: Bool, selections: [CodeWorkspaceSelection]?, supportsDecisions: Bool) -> CodeEnvironmentMode? {
        if let mode = decision?.mode { return mode }
        if decision?.workspaces != nil { return .attached }
        if !isNewChat && supportsDecisions { return .withoutAttached }
        if selections != nil { return .attached }
        if required && supportsDecisions { return .withoutAttached }
        return nil
    }

    struct SubmissionContext: Sendable {
        var recoveryPending: Bool
        var required: Bool
        var replacingDecision: Bool
        var inferredMode: CodeEnvironmentMode?
        var supportsEnvironmentDecisions: Bool
    }

    /// `resolveCodeWorkspaceSubmission`. A replacement in flight has no
    /// decided answer yet, so the send waits.
    static func resolveSubmission(_ submission: SubmissionContext, _ context: SelectionContext, _ candidate: [CodeWorkspaceSelection]?, mode candidateMode: CodeEnvironmentMode?) -> CodeWorkspaceSubmission? {
        if submission.recoveryPending { return nil }
        if !submission.required { return CodeWorkspaceSubmission() }
        if submission.replacingDecision { return nil }
        let requestedMode = candidateMode ?? submission.inferredMode
            ?? (candidate.map { isValid($0) && !$0.isEmpty } == true ? .attached : nil)
        if requestedMode == .withoutAttached {
            return submission.supportsEnvironmentDecisions ? CodeWorkspaceSubmission(mode: .withoutAttached) : nil
        }
        if requestedMode == nil && submission.supportsEnvironmentDecisions {
            return CodeWorkspaceSubmission(mode: .withoutAttached)
        }
        guard let workspaces = resolveSelections(context, candidate) else { return nil }
        return CodeWorkspaceSubmission(mode: .attached, workspaces: workspaces)
    }

    // MARK: Draft picks

    /// `reconcileDraftWorkspaceCheckout`: keep only the additional workspaces
    /// usable under the pick's checkout mode.
    static func reconcileCheckout(_ selection: CodeWorkspaceSelection, target: CodeWorkspaceEnvironmentResult?, inheritCheckout: Bool) -> CodeWorkspaceSelection {
        let previous = target?.selected
        var next = selection
        next.additionalWorkspaceIds = nil
        next.checkout = selection.checkout ?? (inheritCheckout ? previous?.checkout : nil)
        guard let target, let previous, previous.workspaceId == selection.workspaceId else { return next }
        let additional = previous.additionalWorkspaceIds?.filter { id in
            isCheckoutAvailable(
                next.checkout,
                workspace: target.workspaces.first { $0.id == id },
                allowSelection: target.environment.configSchema?.workspaces?.allowCheckoutSelection == true
            ) && target.workspaces.contains { $0.id == id }
        }
        next.additionalWorkspaceIds = additional?.isEmpty == false ? additional : nil
        return next
    }

    /// The web's `selectWorkspace`: the chat's draft selections after the
    /// reader picks a workspace. The pick takes over the agents that may
    /// choose its machine; other machines keep the agents they still serve.
    /// `inheritCheckout` keeps the machine's earlier checkout on a new
    /// workspace; choosing `auto` clears it instead.
    public static func pick(_ selection: CodeWorkspaceSelection, current: [CodeWorkspaceSelection]?, derivation: CodeWorkspaceDerivation, inheritCheckout: Bool = true) -> [CodeWorkspaceSelection] {
        let target = derivation.environments.first { $0.id == selection.environmentId }
        var picked = reconcileCheckout(selection, target: target, inheritCheckout: inheritCheckout)
        let environmentIds = Set(derivation.environments.map(\.id))
        let replacedIds = Set((derivation.machineOptionGroups ?? []).filter { $0.contains(picked.environmentId) }.flatMap { $0 })
        let owners = (derivation.machineChoiceOwners ?? []).filter { $0.environmentIds.contains(picked.environmentId) }.map(\.agentId)
        let retained = (current ?? derivation.selections ?? []).compactMap { existing -> CodeWorkspaceSelection? in
            guard environmentIds.contains(existing.environmentId), existing.environmentId != picked.environmentId else { return nil }
            let remaining = existing.agentIds?.filter { !owners.contains($0) }
            let fixed = derivation.fixedMachineIds.contains(existing.environmentId)
            if !fixed, existing.agentIds == nil ? replacedIds.contains(existing.environmentId) : remaining?.isEmpty == true { return nil }
            var kept = existing
            kept.agentIds = remaining?.isEmpty == false ? remaining : nil
            return kept
        }
        if !owners.isEmpty { picked.agentIds = owners }
        return (retained + [picked]).sorted { $0.environmentId < $1.environmentId }
    }

    // MARK: Transitions

    /// `chosenWorkspaceId`: a sole advertised workspace counts as chosen until changed.
    public static func chosenWorkspaceId(_ target: CodeWorkspaceEnvironmentResult, choices: [String: CodeWorkspaceSelection]) -> String? {
        if let choice = choices[target.id], target.workspaces.contains(where: { $0.id == choice.workspaceId }) {
            return choice.workspaceId
        }
        return target.workspaces.count == 1 ? target.workspaces[0].id : nil
    }

    /// The whole decision a move or attach confirms, or nil until every
    /// target has a usable workspace. A mixed predecessor needs a deliberate
    /// checkout, never an automatic fallback.
    public static func transitionProposal(_ transition: CodeWorkspaceTransition, choices: [String: CodeWorkspaceSelection]) -> [CodeWorkspaceSelection]? {
        let chosen = transition.targets.compactMap { target -> CodeWorkspaceSelection? in
            guard let workspaceId = chosenWorkspaceId(target, choices: choices),
                  case let .some(checkout) = transitionCheckout(transition, target: target, choices: choices)
            else { return nil }
            let owners = target.selectionOwners ?? []
            return CodeWorkspaceSelection(
                environmentId: target.id,
                workspaceId: workspaceId,
                agentIds: owners.isEmpty ? nil : owners,
                checkout: checkout
            )
        }
        let proposed = transition.retained + chosen
        guard chosen.count == transition.targets.count, !proposed.isEmpty else { return nil }
        let usable = chosen.allSatisfy { selection in
            let target = transition.targets.first { $0.id == selection.environmentId }
            return isCheckoutAvailable(
                selection.checkout,
                workspace: target?.workspaces.first { $0.id == selection.workspaceId },
                allowSelection: target?.environment.configSchema?.workspaces?.allowCheckoutSelection == true
            )
        }
        return usable ? proposed : nil
    }

    /// The checkout a transition target carries: the reader's pick, else the
    /// predecessor's single mode. A mixed predecessor has none until the
    /// reader picks one (`.none`); `.some(nil)` is the worker's default.
    public static func transitionCheckout(_ transition: CodeWorkspaceTransition, target: CodeWorkspaceEnvironmentResult, choices: [String: CodeWorkspaceSelection]) -> String?? {
        if let checkout = choices[target.id]?.checkout { return .some(checkout) }
        let previous = transition.from.filter { selection in
            selection.environmentId == target.id
                || selection.agentIds?.contains(where: { target.selectionOwners?.contains($0) == true }) == true
        }
        let priorModes = Set((previous.isEmpty ? transition.from : previous).map(\.checkout))
        return priorModes.count > 1 ? .none : .some(priorModes.first ?? nil)
    }

    /// Whether the chosen workspace routes `.worktrees/<name>` commands to their
    /// own lane (the web's linked-worktrees chip): only on shared files.
    public static func showsLinkedWorktrees(_ target: CodeWorkspaceEnvironmentResult) -> Bool {
        guard let selected = target.selected,
              let workspace = target.workspaces.first(where: { $0.id == selected.workspaceId }) else { return false }
        let allowSelection = target.environment.configSchema?.workspaces?.allowCheckoutSelection == true
        let usesIsolation = selected.checkout != "source" && workspace.supportsWorktree
        return !usesIsolation
            && workspace.workspaceScopes?.contains("git_linked_worktree") == true
            && target.environment.configSchema?.workspaces?.linkedWorktrees != false
            && isCheckoutAvailable(selected.checkout, workspace: workspace, allowSelection: allowSelection)
    }

    // MARK: Status

    /// `aggregateState`: the worst machine wins.
    static func aggregateState(required: Bool, complete: Bool, environments: [CodeWorkspaceEnvironmentResult], selections: [CodeWorkspaceSelection]?) -> CodeWorkspaceState {
        if !required { return .notRequired }
        if !complete || environments.contains(where: { $0.state == .unavailable }) { return .unavailable }
        if environments.contains(where: { $0.state == .unsupported }) { return .unsupported }
        if environments.contains(where: { $0.state == .missing }) { return .missing }
        if environments.contains(where: { $0.state == .loading }) { return .loading }
        return selections == nil ? .choose : .ready
    }

    /// `resolveCodeWorkspace`: the whole derivation, in the order the web computes it.
    public static func derive(_ inputs: CodeWorkspaceInputs) -> CodeWorkspaceDerivation {
        let protocolSupport = inputs.protocolSupport
        let supportsDecisions = protocolSupport.supportsEnvironmentDecisions
        let reachable = CodeApprovalRules.reachableAgents(
            roots: [inputs.primaryAgent, inputs.addedAgent],
            expectedRootIds: [inputs.agentId, inputs.addedAgentId],
            lookup: inputs.agents,
            capabilities: inputs.capabilities
        )
        // Only a recorded decision is sealed; before the deployment advertises
        // decisions, a saved chat stays locked for the whole rollout.
        let storedSelections = inputs.decision?.workspaces
        let isNewChat = inputs.conversationId == nil || inputs.conversationId == "new"
        let holdsDecision = inputs.decision?.environmentMode != nil || storedSelections?.isEmpty == false
        let locked = !isNewChat && (holdsDecision || !supportsDecisions)
        let undecided = !locked

        let metadata = Self.metadata(inputs, reachableAgents: reachable.agents, undecided: undecided)
        let requirement = Self.requirement(inputs, reachableComplete: reachable.complete, metadata: metadata)
        let attachedEnvironmentIds = Set(metadata.environments.map(\.id))
        let environments = Self.environments(
            inputs,
            metadata: metadata,
            attachedEnvironmentIds: attachedEnvironmentIds,
            undecided: undecided,
            locked: locked,
            required: requirement.required,
            reachableAgents: reachable.agents
        )
        let context = SelectionContext(
            required: requirement.required,
            selectionMetadataComplete: requirement.selectionMetadataComplete,
            attachedEnvironmentIds: attachedEnvironmentIds,
            formerEnvironmentIds: metadata.formerEnvironmentIds,
            environmentResults: environments.results,
            supportsWorkspaceInheritance: protocolSupport.supportsWorkspaceInheritance,
            config: inputs.config,
            primaryAgent: inputs.primaryAgent,
            addedAgent: inputs.addedAgent,
            agents: inputs.agents,
            reachableAgents: reachable.agents,
            capabilities: inputs.capabilities
        )
        let selections = resolveSelections(context, storedSelections)
        let inferredMode = inferMode(decision: inputs.decision, isNewChat: isNewChat, required: requirement.required, selections: selections, supportsDecisions: supportsDecisions)
        let submission = SubmissionContext(
            recoveryPending: inputs.recoveryPending,
            required: requirement.required,
            replacingDecision: inputs.replacingDecision,
            inferredMode: inferredMode,
            supportsEnvironmentDecisions: supportsDecisions
        )
        let canSubmit = resolveSubmission(submission, context, storedSelections, mode: inputs.decision?.mode) != nil

        // `resolveCodeWorkspaceStatus`
        var state: CodeWorkspaceState
        if inferredMode == .withoutAttached && (inputs.decision?.mode == .withoutAttached || locked) {
            state = .withoutAttached
        } else if requirement.configurationPending {
            state = .loading
        } else {
            state = aggregateState(required: requirement.required, complete: requirement.metadataComplete, environments: environments.results, selections: selections)
        }
        var transition: CodeWorkspaceTransition?
        if protocolSupport.supportsEnvironmentMoves, locked, requirement.selectionMetadataComplete, state != .loading,
           let conversationId = inputs.conversationId {
            let configured = inputs.config?.environments
            let from = storedSelections ?? []
            let previous = from.filter { !attachedEnvironmentIds.contains($0.environmentId) }.map { selection in
                CodeNamedRef(id: selection.environmentId, name: configured?.first { $0.id == selection.environmentId }?.name)
            }
            let retained = environments.results.compactMap { $0.state == .ready ? $0.selected : nil }
            let targets = environments.results.filter { $0.state == .choose || (protocolSupport.supportsWorkspaceRecovery && $0.state == .missing) }
            // A transition replaces the decision whole, so one that cannot name
            // every machine would seal a decision the next turn refuses.
            let coversEveryEnvironment = retained.count + targets.count == environments.results.count
            if protocolSupport.supportsEnvironmentTransitions, state == .withoutAttached, inputs.decision?.mode == .withoutAttached,
               !targets.isEmpty, coversEveryEnvironment {
                transition = CodeWorkspaceTransition(kind: .attach, conversationId: conversationId, from: from, previous: previous, retained: retained, targets: targets, detachable: false)
            } else if inferredMode == .attached, !from.isEmpty, state == .choose || !canSubmit || environments.results.isEmpty {
                let move = CodeWorkspaceTransition(
                    kind: .move,
                    conversationId: conversationId,
                    from: from,
                    previous: previous,
                    retained: coversEveryEnvironment ? retained : [],
                    targets: coversEveryEnvironment ? targets : [],
                    detachable: protocolSupport.supportsEnvironmentTransitions
                )
                if !move.targets.isEmpty || !move.retained.isEmpty || move.detachable {
                    transition = move
                    if state == .choose || (protocolSupport.supportsWorkspaceRecovery && state == .missing && coversEveryEnvironment) {
                        state = .relocatable
                    }
                }
            } else if protocolSupport.supportsEnvironmentTransitions, inferredMode == .attached, !from.isEmpty, state == .ready {
                transition = CodeWorkspaceTransition(kind: .detach, conversationId: conversationId, from: from, previous: previous, retained: retained, targets: targets, detachable: true)
            }
        }
        var additionalWorkspaceDecision: (conversationId: String, from: [CodeWorkspaceSelection])?
        if protocolSupport.supportsEnvironmentMoves, locked, inferredMode == .attached,
           let conversationId = inputs.conversationId, !conversationId.isEmpty,
           let stored = storedSelections, !stored.isEmpty,
           environments.results.contains(where: { result in
               result.state == .ready
                   && result.environment.configSchema?.workspaces?.allowAdditionalWorkspaces == true
                   && (result.workspaces.count > 1 || result.selected?.additionalWorkspaceIds?.isEmpty == false)
           }) {
            additionalWorkspaceDecision = (conversationId, stored)
        }
        let visible = inputs.recoveryPending
            || additionalWorkspaceDecision != nil
            || transition != nil
            || (requirement.required && (!locked || !canSubmit || inferredMode == .withoutAttached))

        return CodeWorkspaceDerivation(
            required: requirement.required,
            supportsEnvironmentDecisions: supportsDecisions,
            locked: locked,
            mode: inferredMode,
            state: state,
            canSubmit: canSubmit,
            visible: visible,
            environments: environments.results,
            machineOptions: environments.machineOptions,
            machineOptionGroups: environments.machineOptionGroups,
            machineChoiceOwners: environments.machineChoiceOwners,
            fixedMachineIds: environments.fixedMachineIds,
            transition: transition,
            additionalWorkspaceDecision: additionalWorkspaceDecision,
            selections: selections,
            preferenceAgentIds: metadata.preferenceAgentIds,
            context: context,
            submissionContext: submission
        )
    }
}
