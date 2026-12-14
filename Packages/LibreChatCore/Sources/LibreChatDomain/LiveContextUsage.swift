import Foundation

/// One model call's provider usage, as `on_token_usage` reports it.
public struct TokenUsageEvent: Codable, Equatable, Hashable, Sendable {
    public var inputTokens: Double?
    public var outputTokens: Double?
    public var totalTokens: Double?
    public var cacheCreation: Double?
    public var cacheRead: Double?
    public var model: String?
    public var provider: String?
    /// Set for calls outside the primary context (summaries, subagents, labels).
    public var usageType: String?
    public var runID: String?
    public var sequence: Double?
    /// The backend's own price of the call, present when cost display is on.
    public var cost: Double?
    /// The raw payload, the dedupe key of an event without `runId` and `seq`.
    public var fingerprint: String

    public init(
        inputTokens: Double? = nil,
        outputTokens: Double? = nil,
        totalTokens: Double? = nil,
        cacheCreation: Double? = nil,
        cacheRead: Double? = nil,
        model: String? = nil,
        provider: String? = nil,
        usageType: String? = nil,
        runID: String? = nil,
        sequence: Double? = nil,
        cost: Double? = nil,
        fingerprint: String = ""
    ) {
        self.inputTokens = inputTokens
        self.outputTokens = outputTokens
        self.totalTokens = totalTokens
        self.cacheCreation = cacheCreation
        self.cacheRead = cacheRead
        self.model = model
        self.provider = provider
        self.usageType = usageType
        self.runID = runID
        self.sequence = sequence
        self.cost = cost
        self.fingerprint = fingerprint
    }

    /// Providers whose input count already includes cache reads and writes.
    static let cacheSubsetProviders: Set<String> = [
        "openAI", "azureOpenAI", "google", "vertexai", "xai", "deepseek", "openrouter", "moonshot", "anthropic",
    ]

    private var includesCache: Bool {
        if let provider { return Self.cacheSubsetProviders.contains(provider) }
        return normalizeTokenCount(cacheCreation) + normalizeTokenCount(cacheRead) <= normalizeTokenCount(inputTokens)
    }

    /// `normalizeUsageUnits`: uncached input, and output repaired from the total.
    public var units: BranchUsage {
        let input = normalizeTokenCount(inputTokens)
        let output = normalizeTokenCount(outputTokens)
        let total = normalizeTokenCount(totalTokens)
        let write = normalizeTokenCount(cacheCreation)
        let read = normalizeTokenCount(cacheRead)
        let adjustment = includesCache ? 0 : read + write
        return BranchUsage(
            input: includesCache ? max(0, input - read - write) : input,
            output: total > input + output + adjustment ? total - input - adjustment : output,
            cacheWrite: write,
            cacheRead: read,
            cost: 0,
            costKnown: true
        )
    }

    /// `promptTokensFromUsage`: the full prompt the model saw.
    public var promptTokens: Int {
        let input = normalizeTokenCount(inputTokens)
        return includesCache ? input : input + normalizeTokenCount(cacheRead) + normalizeTokenCount(cacheCreation)
    }

    /// `outputTokensFromUsage`: output including unreported reasoning.
    public var completedOutputTokens: Int {
        max(normalizeTokenCount(outputTokens), normalizeTokenCount(totalTokens) - promptTokens)
    }
}

extension ContextSnapshot {
    /// `reconcileContextUsageFromEvent`: the pre-invoke estimate corrected to
    /// the call's actual prompt, keeping instruction and summary rows.
    public func reconciled(with event: TokenUsageEvent) -> ContextSnapshot {
        var result = self
        let prompt = event.promptTokens
        if prompt > 0 {
            let instructions = normalizeTokenCount(breakdown.instructionTokens)
            let summary = normalizeTokenCount(breakdown.summaryTokens)
            let messages = max(0, prompt - instructions - summary)
            let priorMessages = normalizeTokenCount(breakdown.messageTokens)
            result.breakdown.instructionTokens = Double(instructions)
            result.breakdown.summaryTokens = Double(summary)
            result.breakdown.messageTokens = Double(messages)
            if let priorToolValue = breakdown.toolMessageTokens {
                let priorTools = normalizeTokenCount(priorToolValue)
                var tools = 0
                if priorMessages > 0, priorTools > 0 {
                    tools = min(messages, Int((Double(min(priorTools, priorMessages)) / Double(priorMessages) * Double(messages)).rounded(.toNearestOrAwayFromZero)))
                }
                result.breakdown.toolMessageTokens = Double(tools)
                result.breakdown.toolMessageTokenCounts = Self.scale(
                    breakdown.toolMessageTokenCounts,
                    from: min(priorTools, priorMessages),
                    to: tools
                )
            } else {
                result.breakdown.toolMessageTokens = nil
                result.breakdown.toolMessageTokenCounts = nil
            }
            if let budget = [contextBudget, breakdown.maxContextTokens].compactMap({ $0 }).first(where: \.isFinite) {
                result.remainingContextTokens = Double(max(0, normalizeTokenCount(budget) - prompt))
            }
        }
        result.model = event.model
        result.provider = event.provider
        result.completedOutputTokens = Double(event.completedOutputTokens)
        result.cacheRead = Double(normalizeTokenCount(event.cacheRead))
        result.cacheWrite = Double(normalizeTokenCount(event.cacheCreation))
        return result
    }

    /// `scaleToolMessageTokenCounts`: cumulative apportionment, so the scaled
    /// counts sum to the new share.
    private static func scale(_ counts: [String: Double]?, from oldTotal: Int, to newTotal: Int) -> [String: Double]? {
        guard let counts else { return nil }
        var scaled: [String: Double] = [:]
        var remaining = oldTotal
        var cumulative = 0
        var allocated = 0
        // Insertion order is lost in a Swift dictionary; a stable name order
        // keeps the apportionment deterministic.
        for name in counts.keys.sorted() {
            let count = normalizeTokenCount(counts[name])
            guard count > 0 else { continue }
            let bounded = min(count, remaining)
            remaining -= bounded
            cumulative += bounded
            let target = oldTotal > 0 ? Int((Double(cumulative) / Double(oldTotal) * Double(newTotal)).rounded(.toNearestOrAwayFromZero)) : 0
            let share = target - allocated
            allocated = target
            if share > 0 { scaled[name] = Double(share) }
        }
        return scaled.isEmpty ? nil : scaled
    }
}

/// The in-flight turn's context and usage, as the web's stream usage
/// handlers keep them: the latest live snapshot, provider usage folded once
/// per call, and the output streamed since the last confirmed call.
public struct LiveContextUsage: Codable, Equatable, Hashable, Sendable {
    public private(set) var snapshot: ContextSnapshot?
    public private(set) var runID: String?
    public private(set) var calibrationRatio: Double?
    /// Provider-confirmed usage of this turn's completed calls.
    public private(set) var pending = BranchUsage.empty
    public private(set) var eventCount = 0
    private var folded: Set<String> = []
    private var confirmedOutput = 0
    private var streamedCharacters = 0

    public init() {}

    /// Output streamed in this turn: confirmed calls plus an estimate of the
    /// call still producing text.
    public var liveTokens: Int {
        let ratio = calibrationRatio.flatMap { $0.isFinite && $0 > 0 ? $0 : nil } ?? 1
        return confirmedOutput + normalizeTokenCount((Double(streamedCharacters) / 4 * ratio).rounded(.toNearestOrAwayFromZero))
    }

    /// Pending usage as the meter adds it to the branch, nil before any call.
    public var pendingUsage: BranchUsage? { eventCount > 0 ? pending : nil }

    /// A new pre-invoke snapshot (`contextHandler`).
    public mutating func applyContext(
        _ value: ContextSnapshot,
        runID: String?,
        calibrationRatio: Double?,
        resumedOutputTokens: Double?,
        anchorMessageID: String?,
        responseMessageID: String?
    ) {
        var value = value
        value.completedOutputTokens = resumedOutputTokens ?? value.completedOutputTokens
        value.anchorMessageID = anchorMessageID
        value.responseMessageID = responseMessageID
        snapshot = value
        self.runID = runID
        if let calibrationRatio, calibrationRatio > 0 { self.calibrationRatio = calibrationRatio }
        streamedCharacters = 0
        confirmedOutput = 0
    }

    /// One call's usage (`usageHandler`), ignored when already folded.
    public mutating func applyUsage(_ event: TokenUsageEvent) {
        let key = event.runID != nil && event.sequence != nil
            ? "\(event.runID ?? ""):\(event.sequence.map { String($0) } ?? "")"
            : event.fingerprint
        guard folded.insert(key).inserted else { return }
        let units = event.units
        let cost = event.cost.flatMap { $0.isFinite && $0 >= 0 ? $0 : nil }
        pending.add(BranchUsage(
            input: units.input,
            output: units.output,
            cacheWrite: units.cacheWrite,
            cacheRead: units.cacheRead,
            cost: cost ?? 0,
            costKnown: cost != nil
        ))
        eventCount += 1
        guard event.usageType == nil else { return }
        if var current = snapshot, current.runIDMatches(runID: runID, event: event) {
            let anchor = current.anchorMessageID
            let response = current.responseMessageID
            current = current.reconciled(with: event)
            // Live output stays in the confirmed count until the turn settles.
            current.completedOutputTokens = nil
            current.anchorMessageID = anchor
            current.responseMessageID = response
            snapshot = current
        }
        confirmedOutput += units.output
        streamedCharacters = 0
    }

    /// Streamed text or reasoning (`tapStream`).
    public mutating func applyStreamed(characters: Int) {
        guard characters > 0 else { return }
        streamedCharacters += characters
    }
}

private extension ContextSnapshot {
    /// The snapshot precedes this call, so it must belong to the same run.
    func runIDMatches(runID: String?, event: TokenUsageEvent) -> Bool {
        runID == nil || event.runID == nil || runID == event.runID
    }
}
