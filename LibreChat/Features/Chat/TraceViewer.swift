import LibreChatDomain
import LibreChatProtocol
import SwiftUI

/// The conversation trace, as the web's viewer shows it on a narrow screen:
/// a summary, the record ledger by response and step, and a record inspector.
@Observable
@MainActor
final class TraceViewerModel {
    private let repository: LibreChatRepository
    let conversationID: ConversationID
    private let onUnauthorized: @MainActor () async -> Void

    private var records: [TraceRecord] = []
    /// The page that listed each record, so its detail reads the same project.
    private(set) var sourceByRecord: [String: String] = [:]
    private var nextCursor: String?
    private(set) var model = TraceModel.build(records: [])
    private(set) var isLoading = false
    private(set) var errorMessage: String?
    private var seenTurns = Set<String>()
    private var hasLoaded = false

    var mode: TraceMode = .simple {
        didSet { rebuild() }
    }
    var collapsed = Set<String>()
    var query = ""

    init(repository: LibreChatRepository, conversationID: ConversationID, onUnauthorized: @escaping @MainActor () async -> Void) {
        self.repository = repository
        self.conversationID = conversationID
        self.onUnauthorized = onUnauthorized
    }

    var hasOlder: Bool { nextCursor != nil }
    var recordCount: Int { records.count }
    var rows: [TraceRow] { model.rows(collapsed: collapsed, query: query, labels: TraceRecordPresentation.searchLabels) }

    /// The newest page only: older pages cannot change and reload on demand,
    /// which keeps a refresh to one read of the per-user trace limit.
    func load() async {
        await fetch(cursor: nil, replacing: true)
    }

    /// The viewer's first read. Returning from the inspector reruns the list's
    /// task, which must keep the older pages the reader already loaded.
    func loadIfNeeded() async {
        guard !hasLoaded else { return }
        hasLoaded = true
        await load()
    }

    func loadOlder() async {
        guard let nextCursor else { return }
        await fetch(cursor: nextCursor, replacing: false)
    }

    private func fetch(cursor: String?, replacing: Bool) async {
        guard !isLoading else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            let page = try await repository.tracePage(conversationID: conversationID, cursor: cursor)
            if replacing {
                records = page.records
                sourceByRecord = [:]
            } else {
                let known = Set(records.map(\.id))
                records += page.records.filter { !known.contains($0.id) }
            }
            for record in page.records { sourceByRecord[record.id] = page.sourceId }
            nextCursor = page.nextCursor
            errorMessage = nil
            rebuild()
        } catch is CancellationError {
            return
        } catch {
            if error.isUnauthorized { await onUnauthorized() }
            errorMessage = Self.message(for: error)
        }
    }

    func detail(for node: TraceNode) async throws -> TraceRecordDetail {
        do {
            return try await repository.traceRecord(
                conversationID: conversationID,
                recordID: node.record.id,
                messageID: node.record.messageId,
                sourceID: sourceByRecord[node.record.id]
            )
        } catch {
            if error.isUnauthorized { await onUnauthorized() }
            throw error
        }
    }

    /// The web's `interface.contextCost`, read on its own: a deployment can
    /// hide the context meter and still show costs.
    func showsCost() async -> Bool {
        await repository.traceShowsCost()
    }

    func toggle(_ key: String) {
        if collapsed.contains(key) { collapsed.remove(key) } else { collapsed.insert(key) }
    }

    /// Older responses arrive folded to their summary; the newest one opens.
    private func rebuild() {
        model = TraceModel.build(records: records, mode: mode, hasOlder: hasOlder)
        let newest = model.turns.last?.key
        for turn in model.turns where !seenTurns.contains(turn.key) {
            seenTurns.insert(turn.key)
            if turn.key != newest { collapsed.insert(turn.key) }
        }
    }

    static func message(for error: Error) -> String {
        if (error as? URLError)?.code == .timedOut { return "The tracing service didn't respond in time." }
        if case let LibreChatProtocolError.httpStatus(status, _, _) = error {
            switch status {
            case 404: return "This conversation has no trace available."
            case 429: return "Too many trace requests. Try again in a minute."
            case 504: return "The tracing service didn't respond in time."
            default: break
            }
        }
        return "The tracing service couldn't return this trace."
    }
}

/// How a record reads in the chat's own words (`present.ts`), without the
/// chat-message previews the web joins in.
enum TraceRecordPresentation {
    static func title(of record: TraceRecord) -> String {
        switch record.role {
        case .tools:
            let tools = record.tools ?? []
            if tools.count == 1 { return tools[0] }
            return tools.isEmpty ? "Tool calls" : "Used \(tools.count) tools"
        case .run: return "Agent run"
        case .model: return record.isTitle ? "Named the conversation" : "Model"
        case .stepLabel: return "Step label"
        case .reasoningLabel: return "Reasoning label"
        case .phaseLabel: return "Phase label"
        case .agent, .plumbing, nil: return record.name
        }
    }

    /// The web's `labelsFor`: what a search matches beyond the record's own
    /// name, in the words the ledger shows.
    static func searchLabels(_ record: TraceRecord) -> [String] {
        [kindLabel(of: record), status(record.status), title(of: record)] + (record.tools ?? []) + [record.model].compactMap { $0 }
    }

    static let truncatedNote = "Truncated to this deployment's content limit."

    static func kindLabel(of record: TraceRecord) -> String {
        if TraceModel.isLabelRecord(record) { return "Activity label" }
        if record.role == .tools { return "Tool" }
        if record.role == .agent { return "Agent" }
        switch record.kind {
        case .agent: return "Agent"
        case .generation: return "Model call"
        case .tool: return "Tool"
        case .span: return "Step"
        case .event: return "Event"
        }
    }

    static func icon(of record: TraceRecord) -> String {
        if TraceModel.isLabelRecord(record) { return "tag" }
        if record.role == .tools { return "wrench.and.screwdriver" }
        let kind: TraceRecordKind = record.role == .agent ? .agent : record.kind
        switch kind {
        case .agent: return "person.crop.circle"
        case .generation: return "sparkles"
        case .tool: return "wrench.and.screwdriver"
        case .span: return "flowchart"
        case .event: return "bolt"
        }
    }

    static func status(_ status: TraceStatus) -> String {
        switch status {
        case .ok: "Completed"
        case .running: "In progress"
        case .error: "Error"
        case .warning: "Warning"
        }
    }

    /// The web's `createTraceFormat` durations, in its narrow units.
    static func duration(_ milliseconds: Double) -> String {
        let value = milliseconds.isFinite && milliseconds > 0 ? milliseconds : 0
        if value < 1000 { return "\(Int(value.rounded()))ms" }
        if value < 60_000 {
            return "\((value / 1000).formatted(.number.precision(.fractionLength(0...2))))s"
        }
        if value < 3_600_000 {
            return "\(Int(value / 60_000))m \(Int(value.truncatingRemainder(dividingBy: 60_000) / 1000))s"
        }
        return "\(Int(value / 3_600_000))h \(Int(value.truncatingRemainder(dividingBy: 3_600_000) / 60_000))m"
    }

    /// Running is read from the status, not a missing end: a failed record can lack one too.
    static func duration(of node: TraceNode) -> String {
        if node.record.status == .running { return "In progress" }
        guard let end = node.end else { return "-" }
        return duration(end - node.start)
    }

    static func clock(_ milliseconds: Double) -> String {
        Date(timeIntervalSince1970: milliseconds / 1000).formatted(date: .omitted, time: .standard)
    }

    static func tokens(_ value: Double) -> String {
        value.formatted(.number.notation(.compactName).precision(.fractionLength(0...1)))
    }

    static func cost(_ value: Double) -> String {
        value.formatted(.currency(code: "USD").precision(.fractionLength(value < 1 ? 4 : 2)))
    }
}

struct TraceViewer: View {
    @State private var model: TraceViewerModel
    @State private var showsCost = false
    /// The user message each response answered, by response message id.
    let askedText: (String) -> String?
    @Environment(\.dismiss) private var dismiss

    init(
        repository: LibreChatRepository,
        conversationID: ConversationID,
        askedText: @escaping (String) -> String?,
        onUnauthorized: @escaping @MainActor () async -> Void
    ) {
        _model = State(initialValue: TraceViewerModel(repository: repository, conversationID: conversationID, onUnauthorized: onUnauthorized))
        self.askedText = askedText
    }

    var body: some View {
        NavigationStack {
            List {
                if !model.model.turns.isEmpty {
                    Section { summary }
                }
                if let error = model.errorMessage {
                    Section {
                        VStack(alignment: .leading, spacing: 8) {
                            Label("Couldn't load the trace", systemImage: "exclamationmark.triangle")
                                .font(.headline)
                            Text(error).font(.footnote).foregroundStyle(.secondary)
                            Button("Try again") { Task { await model.load() } }.buttonStyle(.bordered)
                        }
                    }
                }
                if model.model.turns.isEmpty, model.errorMessage == nil, !model.isLoading {
                    ContentUnavailableView(
                        "No trace records yet",
                        systemImage: "chart.bar.doc.horizontal",
                        description: Text("The tracing service has no records for this conversation yet. New traces can take a minute to arrive after a response finishes.")
                    )
                }
                ledger
                if model.hasOlder {
                    Section {
                        Button("Load older records") { Task { await model.loadOlder() } }
                            .disabled(model.isLoading)
                    } footer: {
                        Text("Showing the newest \(model.recordCount) records")
                    }
                }
            }
            .overlay {
                if model.isLoading, model.model.turns.isEmpty { ProgressView("Loading trace") }
            }
            .searchable(text: $model.query, prompt: "Search records")
            .navigationTitle("Trace")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } }
                ToolbarItem(placement: .primaryAction) {
                    Menu("Trace options", systemImage: "ellipsis.circle") {
                        Toggle("All spans", systemImage: "list.bullet.indent", isOn: Binding(
                            get: { model.mode == .full },
                            set: { model.mode = $0 ? .full : .simple }
                        ))
                        Button("Expand all", systemImage: "arrow.down.right.and.arrow.up.left") { model.collapsed = [] }
                        Button("Refresh trace", systemImage: "arrow.clockwise") { Task { await model.load() } }
                    }
                }
            }
            .refreshable { await model.load() }
            .task {
                showsCost = await model.showsCost()
                await model.loadIfNeeded()
            }
            .navigationDestination(for: TraceNode.self) { node in
                TraceRecordInspector(model: model, node: node, showsCost: showsCost)
            }
        }
    }

    private var summary: some View {
        let summary = model.model.summary
        var items: [(String, String)] = [
            ("Duration", TraceRecordPresentation.duration(summary.duration)),
            ("Responses", "\(summary.turns)"),
            ("Model calls", "\(summary.generations)"),
            ("Tool calls", "\(summary.toolCalls)"),
        ]
        if summary.labels > 0 { items.append(("Labels", "\(summary.labels)")) }
        items.append(("Tokens", TraceRecordPresentation.tokens(summary.totalTokens)))
        if showsCost, let cost = summary.cost { items.append(("Cost", TraceRecordPresentation.cost(cost))) }
        if summary.errors > 0 { items.append(("Errors", "\(summary.errors)")) }
        return LazyVGrid(columns: [GridItem(.adaptive(minimum: 90), alignment: .leading)], alignment: .leading, spacing: 10) {
            ForEach(items, id: \.0) { item in
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.0).font(.caption).foregroundStyle(.secondary)
                    Text(item.1).font(.subheadline.weight(.semibold)).monospacedDigit()
                        .foregroundStyle(item.0 == "Errors" ? Color.red : Color.primary)
                }
                .accessibilityElement(children: .combine)
            }
        }
        .padding(.vertical, 4)
        .accessibilityLabel("Trace summary")
    }

    @ViewBuilder
    private var ledger: some View {
        let rows = model.rows
        if rows.isEmpty, !model.query.isEmpty {
            Text("No records match this search.").foregroundStyle(.secondary)
        }
        ForEach(rows) { row in
            switch row {
            case let .turn(turn, expanded):
                turnRow(turn, expanded: expanded)
            case let .step(step, expanded):
                stepRow(step, expanded: expanded)
            case let .record(node, expanded, hasChildren, level):
                recordRow(node, expanded: expanded, hasChildren: hasChildren, level: level)
            }
        }
    }

    private func disclosure(_ expanded: Bool) -> some View {
        Image(systemName: "chevron.right")
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
            .rotationEffect(.degrees(expanded ? 90 : 0))
            .frame(width: 16)
            .accessibilityHidden(true)
    }

    private func turnRow(_ turn: TraceTurn, expanded: Bool) -> some View {
        Button {
            model.toggle(turn.key)
        } label: {
            HStack(alignment: .top, spacing: 8) {
                disclosure(expanded)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Response at \(TraceRecordPresentation.clock(turn.start))").font(.subheadline.weight(.semibold))
                    if let asked = askedText(turn.messageId), !asked.isEmpty {
                        Text("“\(asked)”").font(.caption).foregroundStyle(.secondary).lineLimit(2)
                    }
                    Text(turnDetail(turn)).font(.caption).foregroundStyle(.secondary).monospacedDigit()
                }
                Spacer(minLength: 0)
                if turn.errorCount > 0 {
                    Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.red).accessibilityLabel("Errors")
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityValue(expanded ? "Expanded" : "Collapsed")
    }

    private func turnDetail(_ turn: TraceTurn) -> String {
        var parts = [TraceRecordPresentation.duration(turn.end - turn.start)]
        parts.append(turn.generations == 1 ? "1 model call" : "\(turn.generations) model calls")
        if turn.toolCalls > 0 { parts.append(turn.toolCalls == 1 ? "1 tool call" : "\(turn.toolCalls) tool calls") }
        if showsCost, let cost = turn.cost { parts.append(TraceRecordPresentation.cost(cost)) }
        return parts.joined(separator: " · ")
    }

    private func stepRow(_ step: TraceStep, expanded: Bool) -> some View {
        Button {
            model.toggle(step.key)
        } label: {
            HStack(spacing: 8) {
                disclosure(expanded)
                VStack(alignment: .leading, spacing: 2) {
                    Text(step.origin == "title" ? "Named the conversation" : "Step \(step.index)").font(.subheadline.weight(.medium))
                    if !step.toolNames.isEmpty {
                        Text(toolSummary(step.toolNames)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
                Text(TraceRecordPresentation.duration(step.end - step.start))
                    .font(.caption).foregroundStyle(.secondary).monospacedDigit()
            }
            .padding(.leading, 16)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityValue(expanded ? "Expanded" : "Collapsed")
    }

    private func toolSummary(_ tools: [TraceToolCount]) -> String {
        let shown = tools.prefix(3).map { $0.count > 1 ? "\($0.name) ×\($0.count)" : $0.name }
        let more = tools.count > 3 ? " +\(tools.count - 3) more" : ""
        return shown.joined(separator: ", ") + more
    }

    private func recordRow(_ node: TraceNode, expanded: Bool, hasChildren: Bool, level: Int) -> some View {
        let record = node.record
        return HStack(spacing: 8) {
            if hasChildren {
                Button { model.toggle(record.id) } label: { disclosure(expanded) }
                    .buttonStyle(.plain)
                    .accessibilityLabel(expanded ? "Collapse" : "Expand")
            } else {
                Color.clear.frame(width: 16)
            }
            NavigationLink(value: node) {
                HStack(spacing: 8) {
                    Image(systemName: TraceRecordPresentation.icon(of: record))
                        .foregroundStyle(record.status == .error ? Color.red : Color.accentColor)
                        .frame(width: 20)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(TraceRecordPresentation.title(of: record)).font(.subheadline).lineLimit(1)
                        if let caption = record.model ?? (record.status == .error ? record.statusMessage : nil) {
                            Text(caption).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                    Spacer(minLength: 0)
                    Text(TraceRecordPresentation.duration(of: node))
                        .font(.caption).foregroundStyle(.secondary).monospacedDigit()
                }
            }
            .accessibilityHint(TraceRecordPresentation.kindLabel(of: record))
        }
        .padding(.leading, CGFloat(max(0, level - 1)) * 12)
    }
}

/// One record: when it ran, what it used and, where the deployment shows
/// it, what it was given and wrote.
private struct TraceRecordInspector: View {
    let model: TraceViewerModel
    let node: TraceNode
    let showsCost: Bool
    @State private var detail: TraceRecordDetail?
    @State private var failed = false

    var body: some View {
        let record = node.record
        List {
            Section {
                LabeledContent("Kind", value: TraceRecordPresentation.kindLabel(of: record))
                LabeledContent("Status", value: TraceRecordPresentation.status(record.status))
                LabeledContent("Started", value: TraceRecordPresentation.clock(node.start))
                LabeledContent("Duration", value: TraceRecordPresentation.duration(of: node))
                if let turn = model.model.turns.first(where: { $0.messageId == record.messageId }) {
                    LabeledContent("Into response", value: TraceRecordPresentation.duration(node.start - turn.start))
                }
                if let firstToken = node.firstToken {
                    LabeledContent("Time to first token", value: TraceRecordPresentation.duration(max(0, firstToken - node.start)))
                }
                if let modelName = record.model { LabeledContent("Model", value: modelName) }
                if showsCost, let cost = record.cost { LabeledContent("Cost", value: TraceRecordPresentation.cost(cost)) }
                if let message = record.statusMessage, !message.isEmpty {
                    Text(message).font(.footnote).foregroundStyle(record.status == .error ? .red : .secondary)
                }
            }
            if let usage = record.usage { usageSection(usage) }
            contentSections
            Section("Identifiers") {
                LabeledContent("Record ID") { Text(record.id).textSelection(.enabled).font(.caption.monospaced()) }
                LabeledContent("Recorded as") { Text(record.name).textSelection(.enabled).font(.caption.monospaced()) }
            }
        }
        .navigationTitle(TraceRecordPresentation.title(of: record))
        .navigationBarTitleDisplayMode(.inline)
        .task {
            do {
                detail = try await model.detail(for: node)
            } catch {
                failed = !(error is CancellationError)
            }
        }
    }

    private func usageSection(_ usage: TraceUsage) -> some View {
        Section("Usage") {
            let rows: [(String, Double?)] = [
                ("Input", usage.input), ("Output", usage.output), ("Reasoning", usage.reasoning),
                ("Cache read", usage.cacheRead), ("Cache write", usage.cacheWrite), ("Total", usage.total),
            ]
            ForEach(rows.filter { $0.1 != nil }, id: \.0) { row in
                LabeledContent(row.0, value: (row.1 ?? 0).formatted(.number))
            }
        }
    }

    @ViewBuilder
    private var contentSections: some View {
        if failed {
            Section("Content") { Text("Couldn't load this record's content.").foregroundStyle(.secondary) }
        } else if let detail {
            if !detail.contentAvailable {
                Section("Content") { Text("Input and output aren't shown on this deployment.").foregroundStyle(.secondary) }
            } else if detail.prompt == nil, detail.reply == nil, detail.input == nil, detail.output == nil, detail.metadata == nil {
                Section("Content") { Text("No input, output or metadata was recorded.").foregroundStyle(.secondary) }
            } else {
                if let prompt = detail.prompt {
                    Section {
                        if prompt.omitted > 0 {
                            Text("\(prompt.omitted) earlier messages not shown").font(.caption).foregroundStyle(.secondary)
                        }
                        ForEach(Array(prompt.messages.enumerated()), id: \.offset) { _, message in
                            TraceMessageView(message: message)
                        }
                    } header: {
                        Text("What the model saw")
                    } footer: {
                        if let tools = prompt.tools, !tools.isEmpty { Text("\(tools.count) tools available") }
                    }
                }
                if let reply = detail.reply {
                    Section("What it wrote") { TraceMessageView(message: reply) }
                }
                if detail.prompt == nil, let input = detail.input { rawSection("Input", input) }
                if detail.reply == nil, let output = detail.output { rawSection("Output", output) }
                if let metadata = detail.metadata { rawSection("Metadata", metadata) }
            }
        } else {
            Section("Content") { ProgressView() }
        }
    }

    private func rawSection(_ title: String, _ content: TraceContent) -> some View {
        Section {
            Text(content.value).font(.caption.monospaced()).textSelection(.enabled)
        } header: {
            Text(title)
        } footer: {
            if content.truncated { Text(TraceRecordPresentation.truncatedNote) }
        }
    }
}

private struct TraceMessageView: View {
    let message: TraceMessage

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(heading).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            if let text = message.text, !text.value.isEmpty {
                Text(text.value).font(.callout).textSelection(.enabled)
                if text.truncated {
                    Text(TraceRecordPresentation.truncatedNote).font(.caption2).foregroundStyle(.secondary)
                }
            }
            ForEach(Array((message.toolCalls ?? []).enumerated()), id: \.offset) { _, call in
                VStack(alignment: .leading, spacing: 2) {
                    Text("Asked for \(call.name)").font(.caption.weight(.medium))
                    if let args = call.args, !args.value.isEmpty {
                        Text(args.value).font(.caption.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
                        if args.truncated {
                            Text(TraceRecordPresentation.truncatedNote).font(.caption2).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            if let attachments = message.attachments, !attachments.isEmpty {
                Text("Attached: \(attachments.joined(separator: ", "))").font(.caption).foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var heading: String {
        switch message.role {
        case "system": "Instructions"
        case "user": "User"
        case "tool": "Tool result · \(message.toolName ?? "tool")"
        default: "Assistant"
        }
    }
}

extension LibreChatRepository {
    func traceShowsCost() -> Bool {
        startupConfiguration?.interface?.objectValue?["contextCost"] == .bool(true)
    }
}
