import LibreChatDomain
import LibreChatProtocol
import SwiftUI

/// The web's `formatTokens`: compact notation without a trailing `.0`.
func formatContextTokens(_ count: Int) -> String {
    Double(normalizeTokenCount(count)).formatted(.number.notation(.compactName).precision(.fractionLength(0...1)))
}

/// The web's `formatCost`: an unsupported currency falls back to US dollars at
/// rate 1, so an amount never shows converted under the wrong symbol.
func formatContextCost(_ dollars: Double, code: String?, rate: Double?) -> String {
    var currency = "USD"
    var multiplier = 1.0
    if let candidate = code?.uppercased(), Locale.commonISOCurrencyCodes.contains(candidate) {
        currency = candidate
        if let rate, rate.isFinite, rate > 0 { multiplier = rate }
    }
    let formatter = NumberFormatter()
    formatter.numberStyle = .currency
    formatter.currencyCode = currency
    let base = formatter.maximumFractionDigits
    formatter.minimumFractionDigits = base
    let amount = (dollars.isFinite && dollars > 0 ? dollars : 0) * multiplier
    let smallest = pow(10, -Double(base))
    if amount > 0, amount < smallest {
        return "<" + (formatter.string(from: NSNumber(value: smallest)) ?? "")
    }
    if amount > 0, amount < 1, base > 0 {
        formatter.maximumFractionDigits = base + 2
    }
    return formatter.string(from: NSNumber(value: amount)) ?? ""
}

/// The composer's context ring. Shown only once the branch has used tokens.
struct ContextUsageGauge: View {
    let view: TokenUsageView
    let action: () -> Void

    var body: some View {
        let hasMax = (view.maxTokens ?? 0) > 0
        Button(action: action) {
            ZStack {
                Circle().stroke(.quaternary, lineWidth: 2.5)
                Circle()
                    .trim(from: 0, to: hasMax ? min(max(view.percent / 100, 0), 1) : 0.25)
                    .stroke(tint, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                    .rotationEffect(.degrees(-90))
            }
            .frame(width: 18, height: 18)
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Context usage")
        .accessibilityValue(
            hasMax
                ? "\(formatContextTokens(view.usedTokens)) of \(formatContextTokens(view.maxTokens ?? 0)) tokens used (\(Int(view.percent.rounded()))%)"
                : "\(formatContextTokens(view.usedTokens)) tokens used"
        )
        .accessibilityIdentifier("context-usage")
    }

    private var tint: Color {
        if view.percent >= 95 { return .red }
        if view.percent >= 80 { return .orange }
        return .secondary
    }
}

/// Manual compaction as the card offers it: idle, or queued into a reply.
struct ContextCompactAction {
    let queuesIntoReply: Bool
    let isQueued: Bool
    let isEnabled: Bool
    let perform: () -> Void
}

/// The web's context card: the window breakdown, the conversation's token
/// totals and cost, and manual compaction.
struct ContextUsageSheet: View {
    let view: TokenUsageView
    let settings: ContextUsageSettings
    /// Nil when compaction is not offered for this chat.
    let compact: ContextCompactAction?

    @Environment(\.dismiss) private var dismiss
    @State private var showsToolBreakdown = false
    @State private var showsTotals = false

    private struct Row: Identifiable {
        let id: String
        let label: String
        let value: Int
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    header
                    if let pressure {
                        Label(pressure.text, systemImage: "exclamationmark.triangle.fill")
                            .font(.footnote)
                            .foregroundStyle(pressure.color)
                    }
                }
                Section {
                    if let breakdown {
                        snapshotRows(breakdown)
                    } else {
                        estimateRows
                    }
                }
                if view.hasUsage {
                    Section {
                        DisclosureGroup(isExpanded: $showsTotals) {
                            tokenRow("Input (uncached)", view.branchUsage.input)
                            tokenRow("Output", view.branchUsage.output)
                            tokenRow("Cache read", view.branchUsage.cacheRead)
                            tokenRow("Cache write", view.branchUsage.cacheWrite)
                        } label: {
                            HStack {
                                Text("Token totals")
                                Spacer()
                                if settings.showsCost, view.branchUsage.costKnown, view.branchCost.isFinite {
                                    Text(formatContextCost(view.branchCost, code: settings.currencyCode, rate: settings.currencyRate))
                                        .monospacedDigit()
                                        .foregroundStyle(.secondary)
                                        .accessibilityLabel("Cost \(formatContextCost(view.branchCost, code: settings.currencyCode, rate: settings.currencyRate))")
                                }
                            }
                        }
                    }
                }
                if settings.showsCost, let last = view.lastTurnUsage, last.costKnown, last.cost.isFinite, last.cost > 0 {
                    Section {
                        LabeledContent(
                            "Last response",
                            value: formatContextCost(last.cost, code: settings.currencyCode, rate: settings.currencyRate)
                        )
                    }
                }
                if let compact {
                    Section {
                        Button {
                            compact.perform()
                            dismiss()
                        } label: {
                            HStack {
                                Label(compact.isQueued ? "Compaction queued" : "Compact context", systemImage: "rectangle.compress.vertical")
                                Spacer()
                                if let reclaim = view.compactionReclaim, reclaim > 0 {
                                    Text("Reclaim ≈\(formatContextTokens(reclaim)) tokens")
                                        .font(.footnote)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                        .disabled(!compact.isEnabled || compact.isQueued)
                    } footer: {
                        Text(
                            compact.queuesIntoReply
                                ? "Compacts older context at the next safe point without interrupting this reply."
                                : "Replaces the conversation so far with a summary. Earlier messages stay visible here but are no longer sent to the model."
                        )
                    }
                }
            }
            .navigationTitle("Context usage")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }

    // MARK: - Header

    private var maxTokens: Int? { view.maxTokens.map { normalizeTokenCount($0) } }

    private var percent: Double {
        view.percent.isFinite ? min(max(view.percent, 0), 100) : 0
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text("Context window").foregroundStyle(.secondary)
                if maxTokens != nil {
                    Text("\(Int(percent.rounded()))%").fontWeight(.semibold)
                }
                Spacer()
                Text(maxTokens.map { "\(formatContextTokens(view.usedTokens)) / \(formatContextTokens($0))" }
                    ?? formatContextTokens(view.usedTokens))
                    .foregroundStyle(.secondary)
            }
            .monospacedDigit()
            if maxTokens != nil {
                ProgressView(value: percent, total: 100)
                    .tint(pressure?.color ?? .accentColor)
                    .accessibilityHidden(true)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var pressure: (text: String, color: Color)? {
        if percent >= 95 { return ("Context window is almost full", .red) }
        if percent >= 80 { return ("Context window is filling up", .orange) }
        return nil
    }

    // MARK: - Snapshot breakdown

    private var breakdown: TokenBudgetBreakdown? {
        view.isEstimate ? nil : view.snapshot?.breakdown
    }

    /// The tool-call share of the messages, bounded as the web bounds it.
    private func toolCallTokens(_ breakdown: TokenBudgetBreakdown) -> Int? {
        guard let raw = breakdown.toolMessageTokens else { return nil }
        let retained = normalizeTokenCount(view.snapshot?.retainedToolTokens)
        return min(
            normalizeTokenCount(raw) + retained,
            normalizeTokenCount(breakdown.messageTokens) + retained,
            messageBudget(breakdown)
        )
    }

    private func messageBudget(_ breakdown: TokenBudgetBreakdown) -> Int {
        let instructions = normalizeTokenCount(view.snapshot?.effectiveInstructionTokens ?? breakdown.instructionTokens)
        return max(0, normalizeTokenCount(view.usedTokens) - instructions - normalizeTokenCount(breakdown.summaryTokens))
    }

    private func segments(_ breakdown: TokenBudgetBreakdown) -> [Row] {
        let toolCalls = toolCallTokens(breakdown)
        var rows = [
            Row(id: "messages", label: "Messages", value: max(0, messageBudget(breakdown) - (toolCalls ?? 0))),
            Row(id: "tool-calls", label: "Tool calls", value: toolCalls ?? 0),
            Row(
                id: "system",
                label: "System prompt",
                value: normalizeTokenCount(breakdown.systemMessageTokens) + normalizeTokenCount(breakdown.dynamicInstructionTokens)
            ),
        ]
        if let counts = breakdown.toolTokenCounts {
            let groups = Self.groupToolTokens(counts, deferred: Set(breakdown.deferredToolNames ?? []))
            rows += [
                Row(id: "tools-system", label: "System tools", value: groups.system),
                Row(id: "tools-system-deferred", label: "System tools (deferred)", value: groups.systemDeferred),
                Row(id: "tools-mcp", label: "MCP tools", value: groups.mcp),
                Row(id: "tools-mcp-deferred", label: "MCP tools (deferred)", value: groups.mcpDeferred),
                Row(id: "skills", label: "Skills", value: groups.skills),
                Row(id: "subagents", label: "Subagents", value: groups.subagents),
            ]
        } else {
            rows.append(Row(id: "tools", label: "Tool schemas", value: normalizeTokenCount(breakdown.toolSchemaTokens)))
        }
        rows.append(Row(id: "summary", label: "Summary", value: normalizeTokenCount(breakdown.summaryTokens)))
        return rows
    }

    /// Per-tool result counts, sorted and kept within the tool-call share.
    private func toolBreakdown(_ breakdown: TokenBudgetBreakdown) -> [Row] {
        guard let counts = breakdown.toolMessageTokenCounts else { return [] }
        var remaining = toolCallTokens(breakdown) ?? Int.max
        return counts
            .map { (name: $0.key, tokens: normalizeTokenCount($0.value)) }
            .sorted { $0.tokens > $1.tokens }
            .map { tool in
                let tokens = min(tool.tokens, remaining)
                remaining -= tokens
                return Row(id: tool.name, label: tool.name, value: tokens)
            }
    }

    @ViewBuilder
    private func snapshotRows(_ breakdown: TokenBudgetBreakdown) -> some View {
        let toolCalls = toolCallTokens(breakdown)
        let tools = toolBreakdown(breakdown)
        ForEach(segments(breakdown)) { row in
            if row.value > 0 || (row.id == "tool-calls" && toolCalls != nil) {
                if row.id == "tool-calls", !tools.isEmpty {
                    DisclosureGroup(isExpanded: $showsToolBreakdown) {
                        ForEach(tools) { tokenRow($0.label, $0.value) }
                    } label: {
                        tokenRow(row.label, row.value)
                    }
                } else {
                    tokenRow(row.label, row.value)
                }
                let dynamic = normalizeTokenCount(breakdown.dynamicInstructionTokens)
                if row.id == "system", dynamic > 0 {
                    tokenRow("Agent instructions", dynamic).padding(.leading, 16)
                }
            }
        }
        if let maxTokens {
            tokenRow("Free space", max(0, maxTokens - normalizeTokenCount(view.usedTokens)))
        }
    }

    // MARK: - Estimate

    @ViewBuilder
    private var estimateRows: some View {
        if view.branchTotals.summaryBaseline > 0 {
            tokenRow("Summary", view.branchTotals.summaryBaseline)
        }
        if view.messagesPruned {
            tokenRow("Messages", view.messageTokens + view.liveTokens)
        } else {
            tokenRow("Input", view.branchTotals.input)
            tokenRow("Output", view.branchTotals.output + view.liveTokens)
            if view.estimatedTokens > 0 {
                tokenRow("Estimated", view.estimatedTokens)
            }
        }
        if let toolCalls = view.toolCallTokens, toolCalls > 0 {
            tokenRow("Tool calls", toolCalls).padding(.leading, 16)
        }
        if view.overheadTokens > 0 {
            tokenRow("System prompt", view.overheadTokens)
        }
        if maxTokens == nil {
            Text("Context size unknown").font(.footnote).foregroundStyle(.secondary)
        }
        Text("Estimated from message history").font(.footnote).italic().foregroundStyle(.secondary)
    }

    private func tokenRow(_ label: String, _ value: Int) -> some View {
        LabeledContent(label) {
            Text(formatContextTokens(value)).monospacedDigit()
        }
    }

    /// The web's `groupToolTokens`: built-in, MCP, skill and subagent
    /// schemas, with deferred system and MCP tools split out.
    static func groupToolTokens(_ counts: [String: Double], deferred: Set<String>) -> (
        system: Int, systemDeferred: Int, mcp: Int, mcpDeferred: Int, skills: Int, subagents: Int
    ) {
        var groups = (system: 0, systemDeferred: 0, mcp: 0, mcpDeferred: 0, skills: 0, subagents: 0)
        for (name, raw) in counts {
            let tokens = normalizeTokenCount(raw)
            guard tokens > 0 else { continue }
            if name == "skill" {
                groups.skills += tokens
            } else if name == "subagent" {
                groups.subagents += tokens
            } else if name.contains("_mcp_") {
                if deferred.contains(name) { groups.mcpDeferred += tokens } else { groups.mcp += tokens }
            } else if deferred.contains(name) {
                groups.systemDeferred += tokens
            } else {
                groups.system += tokens
            }
        }
        return groups
    }
}
