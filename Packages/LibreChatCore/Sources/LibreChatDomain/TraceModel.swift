import Foundation

/// A port of the web trace viewer's `model.ts`: a flat, possibly partial
/// record list projected into turns, steps and record trees. Iteration
/// follows record order, as the web's `Map` does, and every sort is stable.

/// `simple` lists the model calls and tools grouped into steps; `full` lists every span as recorded.
public enum TraceMode: String, Hashable, Sendable {
    case simple, full
}

public struct TraceSpan: Hashable, Sendable {
    public var start: Double
    public var end: Double

    public init(start: Double, end: Double) {
        self.start = start
        self.end = end
    }
}

public struct TraceNode: Hashable, Sendable {
    public var record: TraceRecord
    /// Milliseconds since 1970.
    public var start: Double
    /// Nil while the record is still running.
    public var end: Double?
    /// First streamed token, clamped inside the record's own span.
    public var firstToken: Double?
    /// Depth in the ledger tree of the active mode: 0 for a root under its turn or step.
    public var depth = 0
    public var parentId: String?
    public var childIds: [String] = []
    /// The parent the active mode shows: the nearest shown ancestor.
    public var viewParentId: String?
    public var viewChildIds: [String] = []
    /// Whether the active mode lists the record.
    public var shown = true
    public var stepKey: String?
    /// Order among shown records.
    public var sequence = 0
    /// The saved agent the record ran under: its nearest `agent` ancestor's.
    public var agentId: String?
}

public struct TraceToolCount: Hashable, Sendable {
    public var name: String
    public var count: Int

    public init(name: String, count: Int) {
        self.name = name
        self.count = count
    }
}

public struct TraceStep: Hashable, Sendable {
    public var key: String
    public var messageId: String
    /// 1-based among the turn's response-run steps; the title run numbers its own.
    public var index: Int
    /// `run` or `title`.
    public var origin: String
    public var generationId: String?
    /// The tool round that ran the step's calls.
    public var roundId: String?
    public var agentId: String?
    public var rootIds: [String]
    public var start: Double
    public var end: Double
    public var recordCount = 0
    public var errorCount = 0
    public var toolCalls = 0
    /// Tool call counts by tool name, in first-call order.
    public var toolNames: [TraceToolCount] = []
    /// What the step's records cost, when every model call among them has a price.
    public var cost: Double?
    public var sequence = TraceSpan(start: 0, end: 0)
}

public struct TraceTurnAgent: Hashable, Sendable {
    public var agentId: String
    public var recordId: String
}

public struct TraceTurn: Hashable, Sendable {
    public var key: String
    public var messageId: String
    public var start: Double
    public var end: Double
    public var rootIds: [String] = []
    public var stepKeys: [String] = []
    /// Response-run steps only.
    public var steps = 0
    public var recordCount = 0
    public var errorCount = 0
    public var generations = 0
    /// Model calls that wrote an activity label: spend, not work of the response.
    public var labels = 0
    public var toolCalls = 0
    /// Some records hang from a parent that is not loaded: a record limit cut the response.
    public var split = false
    public var agents: [TraceTurnAgent] = []
    /// The response's cost, when every model call has a price and it is all loaded.
    public var cost: Double?
    public var sequence = TraceSpan(start: 0, end: 0)
}

public struct TraceSummary: Hashable, Sendable {
    public var duration: Double = 0
    public var turns = 0
    public var generations = 0
    public var labels = 0
    public var toolCalls = 0
    public var errors = 0
    public var running = 0
    public var inputTokens: Double = 0
    public var outputTokens: Double = 0
    public var totalTokens: Double = 0
    public var cost: Double?
}

/// One ledger row, in display order.
public enum TraceRow: Hashable, Sendable, Identifiable {
    case turn(TraceTurn, expanded: Bool)
    case step(TraceStep, expanded: Bool)
    case record(TraceNode, expanded: Bool, hasChildren: Bool, level: Int)

    public var id: String {
        switch self {
        case let .turn(turn, _): turn.key
        case let .step(step, _): step.key
        case let .record(node, _, _, _): node.record.id
        }
    }
}

public struct TraceModel: Hashable, Sendable {
    public var mode: TraceMode
    public var nodes: [String: TraceNode]
    public var steps: [String: TraceStep]
    public var turns: [TraceTurn]
    public var start: Double
    public var end: Double
    /// Shown records: the extent of the sequence scale.
    public var count: Int
    public var summary: TraceSummary

    public static func turnKey(_ messageId: String) -> String { "turn:\(messageId)" }

    /// Keyed by the step's own record, so a fold survives an older page renumbering the steps.
    public static func stepKey(_ messageId: String, origin: String, anchorId: String) -> String {
        "step:\(messageId):\(origin):\(anchorId)"
    }

    /// A model call that wrote one of the activity labels the chat shows while a response runs.
    public static func isLabelRecord(_ record: TraceRecord) -> Bool {
        record.role == .stepLabel || record.role == .reasoningLabel || record.role == .phaseLabel
    }

    /// A model call of the response itself: it starts a step.
    public static func isModelCall(_ record: TraceRecord) -> Bool {
        record.kind == .generation && !isLabelRecord(record)
    }

    /// A tool, or the round of tool calls a host ran without recording each one.
    public static func isToolWork(_ record: TraceRecord) -> Bool {
        record.kind == .tool || record.role == .tools
    }

    static func isSimpleRecord(_ record: TraceRecord) -> Bool {
        record.kind == .generation || isToolWork(record) || record.status == .error || record.isTitle
    }

    static func isStepAnchor(_ record: TraceRecord) -> Bool {
        record.kind == .generation || isToolWork(record)
    }

    /// Milliseconds since 1970 for an ISO-8601 timestamp, as `Date.parse` reads it.
    public static func milliseconds(_ value: String?) -> Double? {
        guard let value else { return nil }
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let date = fractional.date(from: value) ?? ISO8601DateFormatter().date(from: value)
        return date.map { ($0.timeIntervalSince1970 * 1000).rounded() }
    }
}

// MARK: - Building

private struct Spend {
    var cost = 0.0
    var priced = 0
    var unpriced = 0

    mutating func add(_ record: TraceRecord) {
        if let value = record.cost {
            priced += 1
            cost += value
        } else if record.kind == .generation {
            unpriced += 1
        }
    }

    /// A total only when every model call has a price, so it never under-reports.
    var total: Double? { priced > 0 && unpriced == 0 ? cost : nil }
}

private final class StepGroup {
    var rootIds: [String]
    let lane: String

    init(rootIds: [String], lane: String) {
        self.rootIds = rootIds
        self.lane = lane
    }
}

extension Array {
    /// A sort that keeps equal elements in their order, as `Array.prototype.sort` does.
    fileprivate func stableSorted(by less: (Element, Element) -> Bool) -> [Element] {
        enumerated().sorted { left, right in
            if less(left.element, right.element) { return true }
            if less(right.element, left.element) { return false }
            return left.offset < right.offset
        }.map(\.element)
    }
}

extension TraceModel {
    /// Projects a flat, possibly partial record list into turns of record trees.
    /// `hasOlder`: older records are still to load, so the oldest loaded
    /// response may not be all there.
    public static func build(records: [TraceRecord], mode: TraceMode = .simple, hasOlder: Bool = false) -> TraceModel {
        var builder = Builder(mode: mode)
        builder.load(records)
        return builder.finish(hasOlder: hasOlder)
    }
}

private struct Builder {
    let mode: TraceMode
    var nodes: [String: TraceNode] = [:]
    /// Record order, first sighting kept, as a `Map` keeps it.
    var order: [String] = []
    var steps: [String: TraceStep] = [:]
    var ancestors: [String: String?] = [:]

    init(mode: TraceMode) {
        self.mode = mode
    }

    mutating func load(_ records: [TraceRecord]) {
        for record in records {
            guard let start = TraceModel.milliseconds(record.startTime) else { continue }
            let end = TraceModel.milliseconds(record.endTime).map { max($0, start) }
            let firstToken = TraceModel.milliseconds(record.completionStartTime).map { min(max($0, start), end ?? $0) }
            if nodes[record.id] == nil { order.append(record.id) }
            nodes[record.id] = TraceNode(record: record, start: start, end: end, firstToken: firstToken)
        }
    }

    private static func kindOrder(_ kind: TraceRecordKind) -> Int {
        switch kind {
        case .agent, .span: 0
        case .generation: 1
        case .tool: 2
        case .event: 3
        }
    }

    /// By start; ties are broken causally (the model call that asked comes
    /// before the tool that ran), then by id.
    func less(_ a: String, _ b: String) -> Bool {
        let left = nodes[a]
        let right = nodes[b]
        let leftStart = left?.start ?? 0
        let rightStart = right?.start ?? 0
        if leftStart != rightStart { return leftStart < rightStart }
        let leftKind = Self.kindOrder(left?.record.kind ?? .span)
        let rightKind = Self.kindOrder(right?.record.kind ?? .span)
        if leftKind != rightKind { return leftKind < rightKind }
        return a < b
    }

    func sorted(_ ids: [String]) -> [String] {
        ids.stableSorted { less($0, $1) }
    }

    /// Cuts every parent cycle so each record hangs from exactly one root. A
    /// record whose parent is unloaded, in another turn, or closes a loop
    /// becomes a root of its own turn instead of disappearing.
    mutating func resolveParents() {
        for id in order {
            guard let node = nodes[id] else { continue }
            let parentId = node.record.parentId
            let parent = parentId.flatMap { nodes[$0] }
            nodes[id]?.parentId = parent != nil && parentId != id && parent?.record.messageId == node.record.messageId
                ? parentId
                : nil
        }
        var settled = Set<String>()
        for id in order {
            var path: [String] = []
            var onPath = Set<String>()
            var current: String? = id
            var previous: String?
            while let candidate = current, !settled.contains(candidate) {
                if onPath.contains(candidate) {
                    nodes[previous ?? candidate]?.parentId = nil
                    break
                }
                path.append(candidate)
                onPath.insert(candidate)
                previous = candidate
                current = nodes[candidate]?.parentId
            }
            settled.formUnion(path)
        }
    }

    /// Stamps each record with its nearest `agent` ancestor's saved agent.
    mutating func resolveAgents() {
        var resolved: [String: String?] = [:]
        for id in order {
            var path: [String] = []
            var current: String? = id
            var agentId: String?
            while let candidate = current, let node = nodes[candidate] {
                if let cached = resolved[candidate] {
                    agentId = cached
                    break
                }
                path.append(candidate)
                if let own = node.record.agentId {
                    agentId = own
                    break
                }
                current = node.parentId
            }
            for visited in path {
                resolved[visited] = .some(agentId)
                nodes[visited]?.agentId = agentId
            }
        }
    }

    /// Nearest model or tool ancestor, cached with path compression.
    mutating func nearestStepAncestor(_ id: String) -> String? {
        var path: [String] = []
        var current = id
        var result: String?
        while true {
            if let cached = ancestors[current] {
                result = cached
                break
            }
            path.append(current)
            guard let parentId = nodes[current]?.parentId, let parent = nodes[parentId] else {
                result = nil
                break
            }
            if TraceModel.isStepAnchor(parent.record) {
                result = parentId
                break
            }
            current = parentId
        }
        for visited in path { ancestors[visited] = .some(result) }
        return result
    }

    /// Whether the simple mode lists a record. A turn with no model call,
    /// tool or failure yet lists its wrappers, so something shows as running.
    func isListed(_ node: TraceNode, turnsWithWork: Set<String>) -> Bool {
        TraceModel.isSimpleRecord(node.record)
            || (node.parentId == nil && !turnsWithWork.contains(node.record.messageId))
    }

    mutating func resolveViewTree(turnsWithWork: Set<String>) {
        for id in order {
            guard let node = nodes[id] else { continue }
            let shown = mode == .full || isListed(node, turnsWithWork: turnsWithWork)
            nodes[id]?.shown = shown
        }
        for id in order where nodes[id]?.shown == true {
            let viewParent = mode == .full ? nodes[id]?.parentId : nearestStepAncestor(id)
            nodes[id]?.viewParentId = viewParent
            if let viewParent { nodes[viewParent]?.viewChildIds.append(id) }
        }
    }

    /// The model calls and tools that hang directly from a turn once every
    /// other span is rolled up, in either mode.
    mutating func stepRoots(turnsWithWork: Set<String>) -> [String: [String]] {
        var roots: [String: [String]] = [:]
        for id in order {
            guard let node = nodes[id], isListed(node, turnsWithWork: turnsWithWork) else { continue }
            guard nearestStepAncestor(id) == nil else { continue }
            roots[node.record.messageId, default: []].append(id)
        }
        return roots
    }

    // MARK: Steps

    func unloadedParent(of id: String) -> String? {
        guard let parentId = nodes[id]?.record.parentId, nodes[parentId] == nil else { return nil }
        return parentId
    }

    /// A wrapper that only frames one model call is no lane of its own: the
    /// lane is the unloaded parent it shares with the round the call asked for.
    func laneAbove(_ id: String) -> String? {
        nodes[id]?.record.role == .plumbing ? unloadedParent(of: id) : nil
    }

    /// Groups a turn's roots into steps: each model call starts one and the
    /// tools that follow it belong to it. Returns the tool calls counted from
    /// round names.
    mutating func groupSteps(_ turn: inout TraceTurn, rootIds: [String], privateWrappers: Set<String>) -> Int {
        var namedCalls = 0
        var origins: [String] = []
        var rootsByOrigin: [String: [String]] = [:]
        for id in rootIds {
            let origin = nodes[id]?.record.origin ?? "run"
            if rootsByOrigin[origin] == nil { origins.append(origin) }
            rootsByOrigin[origin, default: []].append(id)
        }

        var branches: [String: String] = [:]
        func branchOf(_ id: String) -> String {
            var path: [String] = []
            var current = id
            var branch: String
            while true {
                if let cached = branches[current] {
                    branch = cached
                    break
                }
                path.append(current)
                guard let parent = nodes[current]?.parentId else {
                    branch = laneAbove(current) ?? current
                    break
                }
                if nodes[parent]?.parentId == nil {
                    let framing = nodes[current]?.record.role == .plumbing
                    branch = laneAbove(parent) ?? (framing ? parent : current)
                    break
                }
                current = parent
            }
            for entry in path { branches[entry] = branch }
            return branch
        }
        func laneOf(_ id: String) -> String {
            if let parent = nodes[id]?.parentId { return branchOf(parent) }
            return unloadedParent(of: id) ?? ""
        }

        for origin in origins {
            let roots = sorted(rootsByOrigin[origin] ?? [])
            var groups: [StepGroup] = []
            var latestByLane: [String: StepGroup] = [:]
            var waiting: [StepGroup] = []
            var leading: [String] = []
            for id in roots {
                let record = nodes[id]?.record
                let lane = laneOf(id)
                let current = groups.last
                let isTool = record.map(TraceModel.isToolWork) ?? false
                let asked: StepGroup? = isTool && latestByLane[lane] == nil && waiting.count == 1 ? waiting.first : nil
                if let record,
                   TraceModel.isModelCall(record) || (isTool && latestByLane[lane] == nil && asked == nil) {
                    let group = StepGroup(rootIds: leading + [id], lane: lane)
                    groups.append(group)
                    latestByLane[lane] = group
                    leading = []
                    if TraceModel.isModelCall(record), privateWrappers.contains(lane) { waiting.append(group) }
                } else if let current {
                    (latestByLane[lane] ?? asked ?? current).rootIds.append(id)
                    if let asked {
                        latestByLane[lane] = asked
                        waiting.removeAll { $0 === asked }
                    }
                } else {
                    leading.append(id)
                }
            }
            if let first = leading.first { groups.append(StepGroup(rootIds: leading, lane: laneOf(first))) }

            for (index, group) in groups.enumerated() {
                let stepRoots = group.rootIds
                let generationId = stepRoots.first { nodes[$0].map { TraceModel.isModelCall($0.record) } ?? false }
                let roundId = stepRoots.last { nodes[$0]?.record.role == .tools }
                let anchor = generationId ?? stepRoots[0]
                let key = TraceModel.stepKey(turn.messageId, origin: origin, anchorId: anchor)
                var step = TraceStep(
                    key: key,
                    messageId: turn.messageId,
                    index: index + 1,
                    origin: origin,
                    generationId: generationId,
                    roundId: roundId,
                    agentId: nodes[anchor]?.agentId,
                    rootIds: stepRoots,
                    start: .infinity,
                    end: -.infinity
                )
                var stack = Array(stepRoots.reversed())
                while let id = stack.popLast() {
                    guard let node = nodes[id], node.stepKey != key else { continue }
                    nodes[id]?.stepKey = key
                    step.recordCount += 1
                    step.start = min(step.start, node.start)
                    step.end = max(step.end, node.end ?? node.start)
                    if node.record.status == .error { step.errorCount += 1 }
                    // Names stand in for tools that were never recorded: only for
                    // the round that ran, and only when it holds no recorded tool.
                    let holdsTools = node.childIds.contains { nodes[$0].map { TraceModel.isToolWork($0.record) } ?? false }
                    let named = node.record.id == roundId && !holdsTools ? (node.record.tools ?? []) : []
                    namedCalls += named.count
                    for name in node.record.kind == .tool ? [node.record.name] : named {
                        step.toolCalls += 1
                        if let at = step.toolNames.firstIndex(where: { $0.name == name }) {
                            step.toolNames[at].count += 1
                        } else {
                            step.toolNames.append(TraceToolCount(name: name, count: 1))
                        }
                    }
                    stack.append(contentsOf: node.viewChildIds.reversed())
                }
                // Spend is the whole subtree's, not the listed projection's.
                var spend = Spend()
                var below = stepRoots
                var counted = Set<String>()
                while let id = below.popLast() {
                    guard let node = nodes[id], !counted.contains(id) else { continue }
                    counted.insert(id)
                    spend.add(node.record)
                    below.append(contentsOf: node.childIds)
                }
                step.cost = spend.total
                steps[key] = step
                turn.stepKeys.append(key)
            }
            if origin == "run" { turn.steps = groups.count }
        }

        turn.stepKeys = turn.stepKeys.stableSorted { a, b in
            let left = steps[a]
            let right = steps[b]
            let leftStart = left?.start ?? 0
            let rightStart = right?.start ?? 0
            if leftStart != rightStart { return leftStart < rightStart }
            return (left?.origin == "title" ? 1 : 0) < (right?.origin == "title" ? 1 : 0)
        }
        return namedCalls
    }

    /// Walks a shown subtree in ledger order, setting depth and sequence.
    mutating func numberSubtree(_ rootIds: [String], next: Int) -> Int {
        var sequence = next
        var stack: [(String, Int)] = rootIds.reversed().map { ($0, 0) }
        while let entry = stack.popLast() {
            let (id, depth) = entry
            guard nodes[id] != nil else { continue }
            nodes[id]?.depth = depth
            nodes[id]?.sequence = sequence
            sequence += 1
            let children = sorted(nodes[id]?.viewChildIds ?? [])
            nodes[id]?.viewChildIds = children
            for child in children.reversed() { stack.append((child, depth + 1)) }
        }
        return sequence
    }

    mutating func finish(hasOlder: Bool) -> TraceModel {
        guard !nodes.isEmpty else {
            return TraceModel(mode: mode, nodes: [:], steps: [:], turns: [], start: 0, end: 0, count: 0, summary: TraceSummary())
        }
        resolveParents()
        resolveAgents()
        let turnsWithWork = Set(order.compactMap { id in
            nodes[id].flatMap { TraceModel.isSimpleRecord($0.record) ? $0.record.messageId : nil }
        })
        resolveViewTree(turnsWithWork: turnsWithWork)
        let rootsByTurn = stepRoots(turnsWithWork: turnsWithWork)

        var turnOrder: [String] = []
        var turnsByMessage: [String: TraceTurn] = [:]
        var summary = TraceSummary()
        var start = Double.infinity
        var end = -Double.infinity
        var spend = Spend()
        var spendByTurn: [String: Spend] = [:]

        for id in order {
            guard let node = nodes[id] else { continue }
            let record = node.record
            let nodeEnd = node.end ?? node.start
            start = min(start, node.start)
            end = max(end, nodeEnd)
            if let parent = node.parentId { nodes[parent]?.childIds.append(id) }

            if turnsByMessage[record.messageId] == nil {
                turnOrder.append(record.messageId)
                turnsByMessage[record.messageId] = TraceTurn(
                    key: TraceModel.turnKey(record.messageId),
                    messageId: record.messageId,
                    start: node.start,
                    end: nodeEnd
                )
            }
            guard var turn = turnsByMessage[record.messageId] else { continue }
            turn.start = min(turn.start, node.start)
            turn.end = max(turn.end, nodeEnd)
            turn.recordCount += 1
            if node.parentId == nil { turn.rootIds.append(id) }
            if record.status == .error {
                turn.errorCount += 1
                summary.errors += 1
            } else if record.status == .running {
                summary.running += 1
            }
            if record.kind == .tool {
                turn.toolCalls += 1
                summary.toolCalls += 1
            }
            if let agentId = record.agentId, !turn.agents.contains(where: { $0.agentId == agentId }) {
                turn.agents.append(TraceTurnAgent(agentId: agentId, recordId: id))
            }
            if record.kind == .generation {
                if TraceModel.isLabelRecord(record) {
                    turn.labels += 1
                    summary.labels += 1
                } else {
                    turn.generations += 1
                    summary.generations += 1
                }
                let input = record.usage?.input ?? 0
                let output = record.usage?.output ?? 0
                summary.inputTokens += input
                summary.outputTokens += output
                summary.totalTokens += record.usage?.total ?? input + output
            }
            spend.add(record)
            spendByTurn[record.messageId, default: Spend()].add(record)
            turnsByMessage[record.messageId] = turn
        }

        var turns = turnOrder.compactMap { turnsByMessage[$0] }.stableSorted { $0.start < $1.start }
        // Parents a record limit cut off, and which of them frame one model call.
        var shared = Set<String>()
        var privateWrappers = Set<String>()
        var splitTurns = Set<String>()
        for id in order {
            guard let record = nodes[id]?.record, let parentId = record.parentId, nodes[parentId] == nil else { continue }
            if record.role == .plumbing || record.role == .model {
                privateWrappers.insert(parentId)
            } else {
                shared.insert(parentId)
            }
            if record.origin == nil { splitTurns.insert(record.messageId) }
        }
        privateWrappers.subtract(shared)

        var sequence = 0
        for index in turns.indices {
            var turn = turns[index]
            turn.split = splitTurns.contains(turn.messageId)
            turn.rootIds = sorted(turn.rootIds)
            var stack = turn.rootIds
            while let id = stack.popLast() {
                guard let children = nodes[id]?.childIds else { continue }
                let ordered = sorted(children)
                nodes[id]?.childIds = ordered
                stack.append(contentsOf: ordered)
            }
            let namedCalls = groupSteps(&turn, rootIds: rootsByTurn[turn.messageId] ?? [], privateWrappers: privateWrappers)
            turn.toolCalls += namedCalls
            summary.toolCalls += namedCalls
            let turnStart = sequence
            if mode == .simple {
                for key in turn.stepKeys {
                    guard let step = steps[key] else { continue }
                    let stepStart = sequence
                    sequence = numberSubtree(step.rootIds, next: sequence)
                    steps[key]?.sequence = TraceSpan(start: Double(stepStart), end: Double(sequence))
                }
            } else {
                sequence = numberSubtree(turn.rootIds, next: sequence)
            }
            turn.sequence = TraceSpan(start: Double(turnStart), end: Double(sequence))
            turns[index] = turn
        }

        summary.turns = turns.count
        summary.duration = end - start
        summary.cost = spend.total
        // A response not all loaded holds only its newest records: their sum is not its cost.
        for index in turns.indices {
            let partial = turns[index].split || (hasOlder && index == 0)
            turns[index].cost = partial ? nil : spendByTurn[turns[index].messageId]?.total
        }
        return TraceModel(mode: mode, nodes: nodes, steps: steps, turns: turns, start: start, end: end, count: sequence, summary: summary)
    }
}

// MARK: - Ledger rows

extension TraceModel {
    /// The ledger's rows in display order (`flattenRows`). A search expands
    /// everything it keeps, so a match is never hidden inside a folded parent.
    public func rows(collapsed: Set<String>, query: String = "", labels: (TraceRecord) -> [String] = { _ in [] }) -> [TraceRow] {
        let normalized = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let filtering = !normalized.isEmpty
        var visible: Set<String>?
        if filtering {
            var kept = Set<String>()
            for (id, node) in nodes where node.shown {
                let record = node.record
                let fields = [record.name, record.model, record.statusMessage].compactMap { $0 } + labels(record)
                guard fields.contains(where: { $0.lowercased().contains(normalized) }) else { continue }
                var current: String? = id
                while let candidate = current, !kept.contains(candidate) {
                    kept.insert(candidate)
                    current = nodes[candidate]?.viewParentId
                }
            }
            visible = kept
        }
        let grouped = mode == .simple
        let recordLevel = grouped ? 3 : 2
        func keep(_ ids: [String]) -> [String] {
            guard let visible else { return ids }
            return ids.filter { visible.contains($0) }
        }

        var rows: [TraceRow] = []
        func pushRecords(_ rootIds: [String]) {
            var stack = Array(rootIds.reversed())
            while let id = stack.popLast() {
                guard let node = nodes[id] else { continue }
                let children = keep(node.viewChildIds)
                let expanded = filtering || !collapsed.contains(id)
                rows.append(.record(node, expanded: expanded, hasChildren: !children.isEmpty, level: node.depth + recordLevel))
                if expanded { stack.append(contentsOf: children.reversed()) }
            }
        }

        for turn in turns {
            let groups: [(key: String, rootIds: [String])] = grouped
                ? turn.stepKeys.map { (key: $0, rootIds: keep(steps[$0]?.rootIds ?? [])) }
                : [(key: turn.key, rootIds: keep(turn.rootIds))]
            let kept = visible == nil ? groups : groups.filter { !$0.rootIds.isEmpty }
            if visible != nil, kept.isEmpty { continue }
            let turnExpanded = filtering || !collapsed.contains(turn.key)
            rows.append(.turn(turn, expanded: turnExpanded))
            guard turnExpanded else { continue }
            guard grouped else {
                pushRecords(kept.first?.rootIds ?? [])
                continue
            }
            for group in kept {
                guard let step = steps[group.key] else { continue }
                let expanded = filtering || !collapsed.contains(step.key)
                rows.append(.step(step, expanded: expanded))
                if expanded { pushRecords(group.rootIds) }
            }
        }
        return rows
    }
}
