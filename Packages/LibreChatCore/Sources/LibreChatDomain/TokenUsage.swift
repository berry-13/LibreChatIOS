import Foundation

// Native port of the web's context usage core (`@librechat/chat` core/usage:
// types, registry, branch and view), so the meter reads the same figures.

/// Token counts come from persisted and provider payloads; malformed values
/// count as zero so one bad entry cannot poison an aggregate.
/// The largest count the meter keeps. The web caps at 2^53; a lower ceiling
/// leaves room to sum millions of hostile values without overflowing `Int`,
/// and no real context or conversation comes near a trillion tokens.
public let tokenCountCeiling = 1 << 40

public func normalizeTokenCount(_ value: Double?) -> Int {
    guard let value, value.isFinite, value > 0 else { return 0 }
    return Int(min(value.rounded(.down), Double(tokenCountCeiling)))
}

public func normalizeTokenCount(_ value: Int?) -> Int {
    guard let value, value > 0 else { return 0 }
    return min(value, tokenCountCeiling)
}

/// Provider-reported usage of one or more responses, in display units.
public struct BranchUsage: Codable, Equatable, Hashable, Sendable {
    public var input: Int
    public var output: Int
    public var cacheWrite: Int
    public var cacheRead: Int
    /// Authoritative USD cost; 0 when cost display was off at save.
    public var cost: Double
    /// Every usage-bearing response summed here carried a cost.
    public var costKnown: Bool

    public static let empty = BranchUsage(input: 0, output: 0, cacheWrite: 0, cacheRead: 0, cost: 0, costKnown: true)

    public init(input: Int, output: Int, cacheWrite: Int, cacheRead: Int, cost: Double, costKnown: Bool) {
        self.input = input
        self.output = output
        self.cacheWrite = cacheWrite
        self.cacheRead = cacheRead
        self.cost = cost
        self.costKnown = costKnown
    }

    public var hasTokens: Bool { input + output + cacheRead + cacheWrite > 0 }

    /// Sum of two records; cost coverage stays complete only if both are.
    public func merging(_ other: BranchUsage) -> BranchUsage {
        BranchUsage(
            input: input + other.input,
            output: output + other.output,
            cacheWrite: cacheWrite + other.cacheWrite,
            cacheRead: cacheRead + other.cacheRead,
            cost: cost + other.cost,
            costKnown: costKnown && other.costKnown
        )
    }

    mutating func add(_ usage: BranchUsage?) {
        guard let usage else { return }
        input += usage.input
        output += usage.output
        cacheWrite += usage.cacheWrite
        cacheRead += usage.cacheRead
        cost += usage.cost
        if !usage.costKnown { costKnown = false }
    }
}

/// The agents SDK's token budget breakdown of one model call.
public struct TokenBudgetBreakdown: Codable, Equatable, Hashable, Sendable {
    public var maxContextTokens: Double?
    public var instructionTokens: Double?
    public var systemMessageTokens: Double?
    public var dynamicInstructionTokens: Double?
    public var toolSchemaTokens: Double?
    public var summaryTokens: Double?
    public var toolCount: Double?
    public var messageCount: Double?
    public var messageTokens: Double?
    public var availableForMessages: Double?
    public var toolTokenCounts: [String: Double]?
    public var deferredToolNames: [String]?
    public var toolMessageTokens: Double?
    public var toolMessageTokenCounts: [String: Double]?

    public init() {}
}

/// A pre-invoke context snapshot of a run, anchored to the message it describes.
public struct ContextSnapshot: Codable, Equatable, Hashable, Sendable {
    public var agentID: String?
    public var breakdown: TokenBudgetBreakdown
    public var contextBudget: Double?
    public var effectiveInstructionTokens: Double?
    public var remainingContextTokens: Double?
    public var model: String?
    public var provider: String?
    public var cacheRead: Double?
    public var cacheWrite: Double?
    /// Output of the final model call, which this pre-invoke snapshot precedes.
    public var completedOutputTokens: Double?
    /// Tool results kept after the snapshot, counted by the run.
    public var retainedToolTokens: Double?
    public var anchorMessageID: String?
    /// Response owning a live snapshot.
    public var responseMessageID: String?

    public init(breakdown: TokenBudgetBreakdown) {
        self.breakdown = breakdown
    }

    /// The measured call configuration; older snapshots without a model and
    /// provider cannot be compared.
    public var configuration: Configuration? {
        guard let model, !model.isEmpty, let provider, !provider.isEmpty else { return nil }
        return Configuration(
            model: model,
            provider: provider,
            agentID: agentID,
            budget: contextBudget ?? breakdown.maxContextTokens,
            instructionTokens: breakdown.instructionTokens,
            toolSchemaTokens: breakdown.toolSchemaTokens
        )
    }

    public struct Configuration: Hashable, Sendable {
        let model: String
        let provider: String
        let agentID: String?
        let budget: Double?
        let instructionTokens: Double?
        let toolSchemaTokens: Double?
    }
}

/// What a message contributes to the context meter, read from the stored message.
public struct MessageTokenUsage: Codable, Equatable, Hashable, Sendable {
    public var tokenCount: Int
    /// Char/4 estimate used in place of an absent (or, for quoted user turns, unreliable) count.
    public var estTokens: Int
    /// Char/4 estimate of the tool-call share of the body.
    public var estToolTokens: Int
    /// Tool results sit outside a counted response's completion total.
    public var estToolResultTokens: Int
    /// The persisted per-response provider usage (`metadata.usage`).
    public var usage: BranchUsage?
    /// Compacted context size for a response whose turn summarized.
    public var summaryUsedTokens: Int?
    /// The persisted snapshot (`metadata.contextUsage`).
    public var snapshot: ContextSnapshot?

    public init(
        tokenCount: Int = 0,
        estTokens: Int = 0,
        estToolTokens: Int = 0,
        estToolResultTokens: Int = 0,
        usage: BranchUsage? = nil,
        summaryUsedTokens: Int? = nil,
        snapshot: ContextSnapshot? = nil
    ) {
        self.tokenCount = tokenCount
        self.estTokens = estTokens
        self.estToolTokens = estToolTokens
        self.estToolResultTokens = estToolResultTokens
        self.usage = usage
        self.summaryUsedTokens = summaryUsedTokens
        self.snapshot = snapshot
    }
}

public struct BranchTotals: Equatable, Sendable {
    public var input = 0
    public var output = 0
    public var counted = 0
    public var total = 0
    public var estTokens = 0
    public var tailEstTokens = 0
    public var estToolTokens = 0
    public var tailEstToolTokens = 0
    public var tailID: String?
    public var containsAnchor = false
    public var usage = BranchUsage.empty
    public var lastTurnUsage: BranchUsage?
    public var summaryBaseline = 0

    public init() {}
}

/// The conversation's per-message index, built from the loaded messages.
public struct TokenUsageIndex: Sendable {
    struct Entry: Sendable {
        var usage: MessageTokenUsage
        var isCreatedByUser: Bool
        var parentID: String?
    }

    private static let noParent = "00000000-0000-0000-0000-000000000000"
    var entries: [String: Entry] = [:]
    /// Persisted snapshots keyed by their message.
    public private(set) var snapshotsByAnchor: [String: ContextSnapshot] = [:]

    public init(messages: [ChatMessage]) {
        for message in messages {
            let usage = message.tokenUsage ?? MessageTokenUsage()
            entries[message.id.rawValue] = Entry(
                usage: usage,
                isCreatedByUser: message.author == .user,
                parentID: message.parentMessageID?.rawValue
            )
            if var snapshot = usage.snapshot {
                snapshot.anchorMessageID = message.id.rawValue
                snapshotsByAnchor[message.id.rawValue] = snapshot
            }
        }
    }

    /// Calls `visit` for each entry from the tail up the parent chain until it returns false.
    private func walk(from tailID: String?, _ visit: (String, Entry) -> Bool) {
        var currentID = tailID
        var guardCount = entries.count
        while let id = currentID, !id.isEmpty, id != Self.noParent, guardCount > 0 {
            guardCount -= 1
            guard let entry = entries[id], visit(id, entry) else { return }
            currentID = entry.parentID
        }
    }

    public func sumBranch(tailID: String?, anchorID: String? = nil) -> BranchTotals {
        guard let tailID, !tailID.isEmpty else { return BranchTotals() }
        var totals = BranchTotals()
        let tail = entries[tailID]
        totals.lastTurnUsage = tail?.isCreatedByUser == false ? tail?.usage.usage : nil
        let tailCounted = (tail?.usage.tokenCount ?? 0) > 0
        totals.tailEstTokens = tailCounted ? 0 : tail?.usage.estTokens ?? 0
        totals.tailEstToolTokens = tailCounted ? 0 : min(tail?.usage.estToolTokens ?? 0, tail?.usage.estTokens ?? 0)
        totals.tailID = tailID
        var contextCapped = false
        walk(from: tailID) { id, entry in
            totals.total += 1
            let tokens = entry.usage
            if !contextCapped, let anchorID, id == anchorID {
                totals.containsAnchor = true
            }
            if !contextCapped, tokens.tokenCount > 0 {
                totals.counted += 1
                if entry.isCreatedByUser { totals.input += tokens.tokenCount } else { totals.output += tokens.tokenCount }
            } else if !contextCapped, tokens.estTokens > 0 {
                totals.estTokens += tokens.estTokens
            }
            if !contextCapped {
                let contribution = tokens.tokenCount > 0 ? tokens.tokenCount : tokens.estTokens
                totals.estToolTokens += min(tokens.estToolTokens, contribution)
            }
            // Spend is cumulative and never truncated at the summary boundary.
            totals.usage.add(tokens.usage)
            if !contextCapped, let baseline = tokens.summaryUsedTokens {
                totals.summaryBaseline = baseline
                contextCapped = true
            }
            return true
        }
        return totals
    }

    /// Message tokens actually sent for an over-window branch: newest that fit.
    public func prunedBranchTokens(tailID: String?, budget: Int, excludeTail: Bool) -> (tokens: Int, toolTokens: Int) {
        guard tailID != nil, budget > 0 else { return (0, 0) }
        var total = 0
        var toolTotal = 0
        var isTail = true
        walk(from: tailID) { _, entry in
            let skip = isTail && excludeTail
            isTail = false
            if !skip {
                let contribution = entry.usage.tokenCount > 0 ? entry.usage.tokenCount : entry.usage.estTokens
                if total + contribution > budget { return false }
                total += contribution
                toolTotal += min(entry.usage.estToolTokens, contribution)
            }
            return (entry.usage.summaryUsedTokens ?? 0) <= 0
        }
        return (total, toolTotal)
    }

    struct AnchorReading: Equatable {
        enum Basis { case remaining, breakdown }
        let used: Int
        let basis: Basis
        let configuration: ContextSnapshot.Configuration?
    }

    /// Readings of the snapshots on the viewed branch, oldest first.
    func anchorSeries(tailID: String?, anchors: [String: ContextSnapshot]) -> [AnchorReading] {
        guard tailID != nil, !anchors.isEmpty else { return [] }
        var series: [AnchorReading] = []
        walk(from: tailID) { id, entry in
            if let snapshot = anchors[id] {
                let budget = normalizeTokenCount(snapshot.contextBudget ?? snapshot.breakdown.maxContextTokens)
                if let remaining = snapshot.remainingContextTokens, budget > 0 {
                    series.append(AnchorReading(
                        used: max(0, budget - normalizeTokenCount(remaining)),
                        basis: .remaining,
                        configuration: snapshot.configuration
                    ))
                } else {
                    let used = normalizeTokenCount(snapshot.effectiveInstructionTokens ?? snapshot.breakdown.instructionTokens)
                        + normalizeTokenCount(snapshot.breakdown.summaryTokens)
                        + normalizeTokenCount(snapshot.breakdown.messageTokens)
                    if used > 0 {
                        series.append(AnchorReading(used: used, basis: .breakdown, configuration: snapshot.configuration))
                    }
                }
            }
            return (entry.usage.summaryUsedTokens ?? 0) <= 0
        }
        return series.reversed()
    }

    /// Tokens of the latest exchange, which a summarization would keep.
    public func latestExchangeTokens(tailID: String?, excludeTail: Bool, summaryOutputTokens: Int = 0) -> Int {
        guard let tailID, !tailID.isEmpty else { return 0 }
        func contribution(_ entry: Entry?) -> Int {
            guard let entry else { return 0 }
            return entry.usage.tokenCount > 0
                ? entry.usage.tokenCount + entry.usage.estToolResultTokens
                : entry.usage.estTokens
        }
        let tail = entries[tailID]
        let parent = entries[tail?.parentID ?? ""]
        var tailTokens = excludeTail ? 0 : contribution(tail)
        if tailTokens > 0, (tail?.usage.summaryUsedTokens ?? 0) > 0 {
            tailTokens = max(0, tailTokens - normalizeTokenCount(summaryOutputTokens))
        }
        return tailTokens + contribution(parent)
    }

    /// Provider usage across every message of every branch.
    public var totalUsage: BranchUsage {
        var usage = BranchUsage.empty
        for entry in entries.values { usage.add(entry.usage.usage) }
        return usage
    }

    /// The deepest snapshot anchor on the viewed branch, stopping at a
    /// summarized response that has none of its own.
    public func branchSnapshotAnchor(tailID: String?, anchors: [String: ContextSnapshot]) -> String? {
        guard tailID != nil, !anchors.isEmpty else { return nil }
        var found: String?
        var currentID = tailID
        var guardCount = entries.count
        while let id = currentID, !id.isEmpty, id != Self.noParent, guardCount > 0 {
            guardCount -= 1
            if anchors[id] != nil {
                found = id
                break
            }
            guard let entry = entries[id], entry.usage.summaryUsedTokens == nil else { break }
            currentID = entry.parentID
        }
        return found
    }
}

/// What the context meter shows, as the web's `deriveTokenUsageView` derives it.
public struct TokenUsageView: Equatable, Sendable {
    public var usedTokens: Int
    public var maxTokens: Int?
    /// 0-100, clamped; 0 when the maximum is unknown.
    public var percent: Double
    /// Derived from per-message counts instead of a backend snapshot.
    public var isEstimate: Bool
    public var snapshot: ContextSnapshot?
    public var branchTotals: BranchTotals
    public var branchUsage: BranchUsage
    public var totalUsage: BranchUsage
    public var lastTurnUsage: BranchUsage?
    public var turnInProgress: Bool
    public var hasUsage: Bool
    public var liveTokens: Int
    public var estimatedTokens: Int
    public var overheadTokens: Int
    public var messageTokens: Int
    public var messagesPruned: Bool
    public var toolCallTokens: Int?
    public var cacheRead: Int?
    public var cacheWrite: Int?
    public var runwayTurns: Int?
    public var compactionReclaim: Int?

    public var branchCost: Double { branchUsage.cost }
    public var totalCost: Double { totalUsage.cost }
}

public struct TokenUsageInputs: Sendable {
    public var index: TokenUsageIndex
    /// The viewed branch's latest message.
    public var tailID: String?
    /// The resolved model limit; snapshots carry their own.
    public var maxContextTokens: Int?
    /// A live run's snapshot, when one is streaming or was last streamed.
    public var liveSnapshot: ContextSnapshot?
    public var isSubmitting = false
    public var turnInProgress = false
    public var activeResponseID: String?
    /// Provider-confirmed usage of the in-flight response.
    public var pendingUsage: BranchUsage?
    public var liveTokens = 0
    /// Cached instruction and tool overhead of the agent or model, 0 until it ran.
    public var modelOverhead = 0

    public init(index: TokenUsageIndex, tailID: String?, maxContextTokens: Int? = nil) {
        self.index = index
        self.tailID = tailID
        self.maxContextTokens = maxContextTokens
    }
}

extension TokenUsageView {
    public init(_ inputs: TokenUsageInputs) {
        let index = inputs.index
        let snapshot = inputs.liveSnapshot
        let storedTotals = index.sumBranch(tailID: inputs.tailID, anchorID: snapshot?.anchorMessageID)
        let anchors = index.snapshotsByAnchor
        let branchSnapshot = index.branchSnapshotAnchor(tailID: storedTotals.tailID, anchors: anchors).flatMap { anchors[$0] }
        let pending = inputs.pendingUsage ?? .empty
        let branchUsage = inputs.turnInProgress ? storedTotals.usage.merging(pending) : storedTotals.usage
        let totalUsage = index.totalUsage.merging(pending)
        var lastTurnUsage = storedTotals.lastTurnUsage
        if inputs.turnInProgress {
            lastTurnUsage = inputs.pendingUsage
        }
        let hasUsage = branchUsage.hasTokens

        let currentActive: Bool
        if let snapshot {
            if inputs.isSubmitting {
                currentActive = inputs.turnInProgress && snapshot.responseMessageID == inputs.activeResponseID
            } else {
                currentActive = snapshot.anchorMessageID != nil && storedTotals.containsAnchor
                    && (snapshot.responseMessageID == nil || snapshot.anchorMessageID == snapshot.responseMessageID)
            }
        } else {
            currentActive = false
        }
        let effective = currentActive ? snapshot : branchSnapshot

        let tailID = storedTotals.tailID
        let series = effective != nil ? index.anchorSeries(tailID: tailID, anchors: anchors) : []
        let completedOutput = normalizeTokenCount(effective?.completedOutputTokens)
        let retainedToolTokens = normalizeTokenCount(effective?.retainedToolTokens)
        let liveOutput = inputs.turnInProgress ? normalizeTokenCount(inputs.liveTokens) : 0
        let remainingForRunway = effective?.remainingContextTokens.map {
            max(0, normalizeTokenCount($0) - completedOutput - retainedToolTokens - liveOutput)
        }
        var runwayTurns: Int?
        if series.count >= 2, let remainingForRunway, let effective {
            let latest = series[series.count - 1]
            let previous = series[series.count - 2]
            let comparable = latest.basis == previous.basis
                && latest.configuration != nil
                && latest.configuration == previous.configuration
                && latest.configuration == effective.configuration
            let growth = comparable ? latest.used - previous.used : 0
            if growth > 0 {
                runwayTurns = max(0, remainingForRunway / growth)
            }
        }

        if let effective {
            let breakdown = effective.breakdown
            let maxTokens = normalizeTokenCount(effective.contextBudget ?? breakdown.maxContextTokens)
            let instructionTokens = normalizeTokenCount(effective.effectiveInstructionTokens ?? breakdown.instructionTokens)
            let messageTokens = normalizeTokenCount(breakdown.messageTokens)
            let summaryTokens = normalizeTokenCount(breakdown.summaryTokens)
            let breakdownUsed = instructionTokens + summaryTokens + messageTokens
            let baseUsed = effective.remainingContextTokens.map {
                max(maxTokens - normalizeTokenCount($0), breakdownUsed)
            } ?? breakdownUsed
            let usedTokens = normalizeTokenCount(max(0, baseUsed) + liveOutput + completedOutput + retainedToolTokens)
            self.init(
                usedTokens: usedTokens,
                maxTokens: maxTokens,
                percent: maxTokens > 0 ? min(Double(usedTokens) / Double(maxTokens) * 100, 100) : 0,
                isEstimate: false,
                snapshot: effective,
                branchTotals: storedTotals,
                branchUsage: branchUsage,
                totalUsage: totalUsage,
                lastTurnUsage: lastTurnUsage,
                turnInProgress: inputs.turnInProgress,
                hasUsage: hasUsage,
                liveTokens: liveOutput,
                estimatedTokens: 0,
                overheadTokens: 0,
                messageTokens: 0,
                messagesPruned: false,
                toolCallTokens: breakdown.toolMessageTokens.map {
                    min(normalizeTokenCount($0), messageTokens) + retainedToolTokens
                },
                cacheRead: normalizeTokenCount(effective.cacheRead),
                cacheWrite: normalizeTokenCount(effective.cacheWrite),
                runwayTurns: runwayTurns,
                compactionReclaim: max(
                    0,
                    messageTokens + completedOutput + retainedToolTokens
                        - index.latestExchangeTokens(tailID: tailID, excludeTail: liveOutput > 0, summaryOutputTokens: summaryTokens)
                )
            )
            return
        }

        // Snapshot-less estimate from the per-message index.
        let maxTokens = inputs.maxContextTokens.map { normalizeTokenCount($0) }
        let liveOnTail = liveOutput > 0
        let overheadTokens = storedTotals.summaryBaseline > 0 ? 0 : normalizeTokenCount(inputs.modelOverhead)
        let estimatedTokens = max(0, storedTotals.estTokens - (liveOnTail ? storedTotals.tailEstTokens : 0))
        let rawMessageTokens = storedTotals.input + storedTotals.output + estimatedTokens
        var messageTokens = rawMessageTokens
        let estimatedToolTokens = max(0, storedTotals.estToolTokens - (liveOnTail ? storedTotals.tailEstToolTokens : 0))
        var toolTokens = min(estimatedToolTokens, messageTokens)
        if let maxTokens, maxTokens > 0 {
            let budget = max(0, maxTokens - storedTotals.summaryBaseline - overheadTokens)
            if messageTokens > budget {
                let pruned = index.prunedBranchTokens(tailID: storedTotals.tailID, budget: budget, excludeTail: liveOnTail)
                messageTokens = pruned.tokens
                toolTokens = min(pruned.toolTokens, messageTokens)
            }
        }
        let usedTokens = normalizeTokenCount(overheadTokens + storedTotals.summaryBaseline + messageTokens + liveOutput)
        self.init(
            usedTokens: usedTokens,
            maxTokens: maxTokens,
            percent: (maxTokens ?? 0) > 0 ? min(Double(usedTokens) / Double(maxTokens ?? 1) * 100, 100) : 0,
            isEstimate: true,
            snapshot: nil,
            branchTotals: storedTotals,
            branchUsage: branchUsage,
            totalUsage: totalUsage,
            lastTurnUsage: lastTurnUsage,
            turnInProgress: inputs.turnInProgress,
            hasUsage: hasUsage,
            liveTokens: liveOutput,
            estimatedTokens: estimatedTokens,
            overheadTokens: overheadTokens,
            messageTokens: messageTokens,
            messagesPruned: messageTokens < rawMessageTokens,
            toolCallTokens: toolTokens > 0 ? toolTokens : nil,
            cacheRead: nil,
            cacheWrite: nil,
            runwayTurns: runwayTurns,
            compactionReclaim: max(0, messageTokens - index.latestExchangeTokens(tailID: storedTotals.tailID, excludeTail: liveOnTail))
        )
    }
}

/// How the deployment shows the context meter (`interface.contextUsage`,
/// `interface.contextCost`, `interface.currency`).
public struct ContextUsageSettings: Equatable, Sendable {
    public var showsCost: Bool
    public var currencyCode: String?
    public var currencyRate: Double?

    public init(showsCost: Bool = false, currencyCode: String? = nil, currencyRate: Double? = nil) {
        self.showsCost = showsCost
        self.currencyCode = currencyCode
        self.currencyRate = currencyRate
    }
}
