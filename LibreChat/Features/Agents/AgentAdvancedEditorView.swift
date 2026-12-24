import LibreChatDomain
import LibreChatProtocol
import SwiftUI
import UIKit

enum CollaborationTool: String, CaseIterable, Identifiable {
    case handoffs, subagents, graphs = "subagent_graphs"
    var id: String { rawValue }

    var title: String {
        switch self {
        case .handoffs: "Handoffs"
        case .subagents: "Subagents"
        case .graphs: "Subagent graphs"
        }
    }

    var detail: String {
        switch self {
        case .handoffs: "Transfer the conversation to another agent or preset."
        case .subagents: "Delegate tasks to individual agents."
        case .graphs: "Run a team in sequence or parallel branches."
        }
    }

    func available(_ config: AgentOrchestrationConfig) -> Bool {
        switch self {
        case .handoffs: true
        case .subagents: config.subagentsEnabled
        case .graphs: config.graphsEnabled
        }
    }

    func added(_ value: AgentOrchestration, config: AgentOrchestrationConfig) -> Bool {
        switch self {
        case .handoffs: !value.handoffs.isEmpty
        case .subagents: value.subagents.isEnabled
        case .graphs: value.subagents.graphsActive(in: config) && value.subagents.graphCount > 0
        }
    }
}

/// The marketplace stages one section at a time. Advanced edits the same
/// settings directly and also offers chain removal and the step limit.
struct AgentAdvancedEditorView: View {
    let agentID: AgentID
    let repository: LibreChatRepository
    let onUnauthorized: @MainActor () async -> Void

    struct MarketplaceEdit {
        let tool: CollaborationTool
        let config: AgentOrchestrationConfig
        let draft: AgentOrchestration
        let apply: (AgentOrchestration) -> Void
    }
    var marketplace: MarketplaceEdit? = nil

    @Environment(\.dismiss) private var dismiss
    @State private var original: AgentOrchestration?
    @State private var edited = AgentOrchestration()
    @State private var config = AgentOrchestrationConfig()
    @State private var agents: [AgentReference] = []
    @State private var targets: [AgentReference] = []
    @State private var targetsState: TargetsState = .loading
    @State private var agentsState: TargetsState = .loading
    @State private var stepsText = ""
    @State private var loadError: String?
    @State private var saveError: String?
    @State private var isSaving = false
    @State private var copiedID = false

    private enum TargetsState { case loading, loaded, failed }

    private var hasChanges: Bool { original.map { $0 != edited } ?? false }

    var body: some View {
        NavigationStack {
            content
                .navigationTitle(marketplace?.tool == .graphs ? "Graphs" : (marketplace?.tool.title ?? "Advanced Settings"))
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") { dismiss() }.disabled(isSaving)
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        if isSaving {
                            ProgressView()
                        } else {
                            Button(marketplace == nil ? "Save" : "Apply") { Task { await save() } }.disabled(!hasChanges)
                        }
                    }
                }
        }
        .interactiveDismissDisabled(hasChanges || isSaving)
        .task { await load() }
    }

    @ViewBuilder private var content: some View {
        if original == nil {
            if let loadError {
                ContentUnavailableView {
                    Label("Advanced settings unavailable", systemImage: "slider.horizontal.3")
                } description: {
                    Text(loadError)
                } actions: {
                    Button("Retry") { Task { await load() } }
                }
            } else {
                ProgressView("Loading…")
            }
        } else {
            Form {
                if let saveError {
                    Section {
                        Label(saveError, systemImage: "exclamationmark.triangle").foregroundStyle(.red)
                    }
                }
                if agentsState == .failed {
                    Section {
                        HStack {
                            Label("Couldn't load your agents.", systemImage: "exclamationmark.triangle")
                                .foregroundStyle(.secondary)
                            Spacer()
                            Button("Retry") { Task { await loadAgents() } }
                        }
                    } footer: {
                        Text("Saved agents can't be added as subagents or handoffs until they load.")
                    }
                }
                let tool = marketplace?.tool
                if config.subagentsEnabled && (tool == nil || tool == .subagents) { subagentsSection }
                if config.graphsEnabled && (tool == nil || tool == .graphs) {
                    SubagentGraphsSection(
                        settings: $edited.subagents, config: config,
                        agents: [AgentReference(id: agentID.rawValue, name: "This agent")] + agentOptions(excluding: []),
                        showSharing: tool == .graphs || !config.subagentsEnabled || !edited.subagents.isEnabled
                    )
                }
                if tool == nil || tool == .handoffs { handoffsSection }
                if tool == nil {
                    if !edited.chain.isEmpty { chainSection }
                    callersSection
                    if config.memoryEnabled { memorySection }
                    stepsSection
                    Section {
                        LabeledContent("Agent ID") {
                            Button {
                                UIPasteboard.general.string = agentID.rawValue
                                copiedID = true
                            } label: {
                                Label(agentID.rawValue, systemImage: copiedID ? "checkmark" : "doc.on.doc")
                                    .labelStyle(.titleAndIcon)
                                    .font(.caption.monospaced())
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                            }
                            .accessibilityLabel(copiedID ? "Agent ID copied to clipboard" : "Copy agent ID")
                        }
                    }
                }
            }
            .disabled(isSaving)
        }
    }

    // MARK: Subagents

    @ViewBuilder private var subagentsSection: some View {
        let subagents = edited.subagents
        Section {
            Toggle(isOn: Binding(get: { edited.subagents.isEnabled }, set: { edited.subagents.setEnabled($0, config: config) })) {
                labelled("Subagents", "Spin up helper agents to handle subtasks.")
            }
            .accessibilityLabel("Enable subagents")
            if subagents.isEnabled {
                Toggle(isOn: Binding(get: { edited.subagents.allowSelf }, set: { edited.subagents.setAllowSelf($0) })) {
                    labelled("Allow self-spawn", "Let this agent delegate focused subtasks to a copy of itself in an isolated context window.")
                }
                if config.fileSharingEnabled {
                    Toggle(isOn: Binding(get: { edited.subagents.shareFiles }, set: { edited.subagents.setShareFiles($0) })) {
                        labelled("Share files with subagents", "Share this message's files with authorized foreground subagents. Generated sandbox files stay private while subagents inspect and refine them. Subagents choose which versions to publish.")
                    }
                }
                ForEach(subagents.agentIds, id: \.self) { id in
                    Text(name(of: id))
                        .swipeActions {
                            Button("Remove", role: .destructive) {
                                edited.subagents.setAgentIds(subagents.agentIds.filter { $0 != id })
                            }
                        }
                        .accessibilityAction(named: "Remove \(name(of: id)) from subagents") {
                            edited.subagents.setAgentIds(subagents.agentIds.filter { $0 != id })
                        }
                }
                if subagents.agentIds.count < config.maxSubagents {
                    agentMenu("Add subagent", options: agentOptions(excluding: Set(subagents.agentIds))) { id in
                        edited.subagents.setAgentIds(subagents.agentIds + [id])
                    }
                } else {
                    Text("Maximum \(config.maxSubagents) subagents reached.").font(.footnote).foregroundStyle(.secondary)
                }
                if !subagents.allowSelf && subagents.agentIds.isEmpty {
                    Label("No subagents available: enable self-spawn or add at least one agent.", systemImage: "person.2")
                        .font(.footnote)
                        .foregroundStyle(.orange)
                }
            }
        } header: {
            Text("Subagents")
        } footer: {
            Text("Subagents run in isolated context windows. Verbose tool output stays scoped to the child; only a summary returns to this agent.")
        }
    }

    // MARK: Handoffs

    @ViewBuilder private var handoffsSection: some View {
        Section {
            if targetsState == .loading { ProgressView() }
            if targetsState == .failed {
                HStack {
                    Text("Could not load model preset handoffs.").foregroundStyle(.secondary)
                    Spacer()
                    Button("Retry") { Task { await loadTargets() } }
                }
            }
            ForEach($edited.handoffs) { $handoff in
                NavigationLink {
                    handoffDetail($handoff)
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(name(of: handoff.target))
                        if !handoff.description.isEmpty {
                            Text(handoff.description).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                .swipeActions {
                    Button("Remove", role: .destructive) { removeHandoff(handoff.id) }
                }
                .accessibilityAction(named: "Remove handoff to \(name(of: handoff.target))") { removeHandoff(handoff.id) }
            }
            if edited.handoffs.count < AgentOrchestration.maxHandoffs {
                agentMenu("Add handoff agent", options: handoffOptions(keeping: nil)) { id in
                    edited.handoffs.append(.init(source: agentID.rawValue, target: id))
                }
            } else {
                Text("Maximum \(AgentOrchestration.maxHandoffs) handoff agents reached.").font(.footnote).foregroundStyle(.secondary)
            }
        } header: {
            HStack {
                Text("Handoffs")
                Spacer()
                Text("\(edited.handoffs.count) / \(AgentOrchestration.maxHandoffs)")
            }
        } footer: {
            Text("Choose which agents or presets can take over this conversation with its history.")
        }
    }

    private func handoffDetail(_ handoff: Binding<AgentOrchestration.Handoff>) -> some View {
        Form {
            AgentSelectionMenu(title: "Agent", selection: handoff.target,
                               options: handoffOptions(keeping: handoff.wrappedValue.target))
            Section("Handoff description") {
                TextField("Transfer to data analyst for statistical analysis", text: handoff.description, axis: .vertical)
            }
            Section("Passthrough content") {
                TextField("What to generate and pass to the handoff agent", text: handoff.prompt, axis: .vertical)
                    .lineLimit(3...8)
            }
            if !handoff.wrappedValue.prompt.isEmpty {
                Section("Content parameter name (default: 'instructions')") {
                    TextField("Label the content passed (default: 'instructions')", text: handoff.promptKey)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                }
            }
        }
        .navigationTitle("Handoff")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func removeHandoff(_ id: UUID) {
        edited.handoffs.removeAll { $0.id == id }
    }

    // MARK: Chain and steps

    @ViewBuilder private var chainSection: some View {
        Section {
            ForEach(Array(edited.chain.enumerated()), id: \.offset) { index, id in
                Text("\(index + 1). \(name(of: id))").foregroundStyle(.secondary)
            }
            Text("Use subagents or handoffs for new orchestration. Remove this chain before migrating.")
                .font(.footnote)
                .foregroundStyle(.secondary)
            Button("Remove chain", role: .destructive) { edited.chain = [] }
        } header: {
            Text("Chain")
        } footer: {
            Text("Agent chains are deprecated. Existing chains still run.")
        }
    }

    private var callersSection: some View {
        Section {
            Toggle("Change model parameters", isOn: Binding(
                get: { edited.allowParameterOverrides ?? true },
                set: { edited.allowParameterOverrides = $0 }
            ))
            Toggle("Add their own instructions", isOn: Binding(
                get: { edited.allowCallerInstructions ?? true },
                set: { edited.allowCallerInstructions = $0 }
            ))
        } header: {
            Text("People who use this agent may")
        } footer: {
            Text("Parameters include reasoning effort in chat. Added instructions follow this agent's own and never replace them.")
        }
    }

    private var memorySection: some View {
        Section {
            if edited.hasMemoryTool && edited.memoryAccess != "none" {
                LabeledContent("Memories", value: "Read and update")
            } else {
                Picker("Memories", selection: $edited.memoryAccess) {
                    if original?.memoryAccess == nil {
                        Text("Not chosen yet").tag(String?.none)
                    }
                    Text("Read only").tag(String?.some("read"))
                    Text("Never").tag(String?.some("none"))
                }
            }
        } footer: {
            Text("What this agent does with the memories of the person using it.")
        }
    }

    @ViewBuilder private var stepsSection: some View {
        Section {
            TextField("System", text: $stepsText)
                .keyboardType(.numberPad)
                .onChange(of: stepsText) { _, text in
                    let digits = text.filter(\.isNumber)
                    if digits != text { stepsText = digits }
                    edited.recursionLimit = digits.isEmpty ? original?.recursionLimit : Int(digits)
                }
                .accessibilityLabel("Max Agent Steps")
        } header: {
            Text("Max Agent Steps")
        } footer: {
            Text("Limits how many steps the agent can take in a run before giving a final response. Default is 25 steps. A step is either an AI API request or a tool usage round. For example, a basic tool interaction takes 3 steps: initial request, tool usage, and follow-up request.")
        }
    }

    // MARK: Pickers

    private func agentMenu(_ title: String, options: [AgentReference], onSelect: @escaping (String) -> Void) -> some View {
        Menu {
            ForEach(options) { option in
                Button(option.name) { onSelect(option.id) }
            }
        } label: {
            Label(title, systemImage: "plus.circle")
        }
        .disabled(options.isEmpty)
    }

    /// Every agent but this one (`useSelectableAgents`).
    private func agentOptions(excluding excluded: Set<String>) -> [AgentReference] {
        agents.filter { $0.id != agentID.rawValue && !excluded.contains($0.id) }
    }

    /// Saved agents and model presets not already a destination; a row
    /// keeps its own.
    private func handoffOptions(keeping current: String?) -> [AgentReference] {
        let taken = Set(edited.handoffs.map(\.target)).subtracting([current].compactMap { $0 })
        var options = (agents + targets).filter { $0.id != agentID.rawValue && !taken.contains($0.id) }
        if let current, !options.contains(where: { $0.id == current }) {
            options.insert(AgentReference(id: current, name: name(of: current)), at: 0)
        }
        var seen = Set<String>()
        return options.filter { seen.insert($0.id).inserted }
    }

    private func name(of id: String) -> String {
        (targets + agents).first { $0.id == id }?.name ?? id
    }

    private func labelled(_ title: String, _ detail: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
            Text(detail).font(.caption).foregroundStyle(.secondary)
        }
    }

    // MARK: Loading and saving

    private func load() async {
        loadError = nil
        if let marketplace {
            config = marketplace.config
            install(marketplace.draft)
            #if DEBUG
            if let audit = ParityAudit.current {
                agents = audit.agents
                if !audit.loading {
                    agentsState = audit.failed ? .failed : .loaded
                    targetsState = audit.failed ? .failed : .loaded
                }
                return
            }
            #endif
            await loadAgents()
            if marketplace.tool == .handoffs { await loadTargets() }
            return
        }
        do {
            async let orchestrationTask = repository.agentOrchestration(id: agentID)
            async let configTask = repository.agentOrchestrationConfig()
            let (orchestration, config) = try await (orchestrationTask, configTask)
            self.config = config
            install(orchestration)
        } catch {
            if error.isUnauthorized { await onUnauthorized() }
            loadError = error.userFacingMessage
        }
        await loadAgents()
        await loadTargets()
    }

    /// The saved agents the pickers offer; a failure keeps the editor usable
    /// and says so, with a retry.
    private func loadAgents() async {
        agentsState = .loading
        do {
            agents = try await repository.agentReferences()
            agentsState = .loaded
        } catch {
            if error.isUnauthorized { await onUnauthorized(); return }
            agentsState = .failed
        }
    }

    private func loadTargets() async {
        targetsState = .loading
        do {
            targets = try await repository.agentHandoffTargets()
            targetsState = .loaded
        } catch {
            if error.isUnauthorized { await onUnauthorized(); return }
            targetsState = .failed
        }
    }

    private func install(_ orchestration: AgentOrchestration) {
        original = orchestration
        edited = orchestration
        stepsText = orchestration.recursionLimit.map(String.init) ?? ""
    }

    private func save() async {
        guard let original, hasChanges, !isSaving else { return }
        if edited.subagents != original.subagents,
           let issue = edited.subagents.rosterIssue(limit: config.maxSubagents) {
            saveError = issue
            return
        }
        if let marketplace {
            marketplace.apply(edited)
            dismiss()
            return
        }
        isSaving = true
        saveError = nil
        defer { isSaving = false }
        do {
            install(try await repository.updateAgentOrchestration(id: agentID, from: original, to: edited))
            dismiss()
        } catch {
            if error.isUnauthorized { await onUnauthorized() }
            saveError = error.userFacingMessage
        }
    }
}
