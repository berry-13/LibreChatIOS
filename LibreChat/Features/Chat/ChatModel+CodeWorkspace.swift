import LibreChatDomain
import LibreChatProtocol
import SwiftUI

/// The machines whose status the composer reads.
struct CodeStatusKey: Hashable {
    let target: ConversationTarget?
    let environmentIds: [String]
}

extension ChatModel {
    /// The web's `useCodeWorkspace` for this chat, nil when its agents run no code.
    var codeWorkspace: CodeWorkspaceDerivation? {
        guard let context = codeContext, codeApprovalTarget == thinkingTarget else { return nil }
        var inputs = context.workspace
        inputs.conversationId = conversation.id.isLocalDraft ? nil : conversation.id.rawValue
        inputs.decision = conversation.code
        inputs.statuses = codeStatuses
        return CodeWorkspaceRules.derive(inputs)
    }

    /// The workspace decision a send carries; nil when the chat needs none.
    var codeWorkspaceSubmission: CodeWorkspaceSubmission? {
        guard let submission = codeWorkspace?.resolveSubmission(conversation.code?.workspaces, mode: conversation.code?.mode),
              submission.mode != nil || submission.workspaces != nil else { return nil }
        return submission
    }

    /// Whether the chat's workspace decision lets a turn start. A saved
    /// agent's chat waits for its configuration, as the web's does.
    var isCodeWorkspaceReady: Bool {
        if let pending = codeContextPendingTarget, pending == thinkingTarget,
           let agentID = pending.agentID, agentID.hasPrefix("agent_") {
            return false
        }
        guard let workspace = codeWorkspace else { return true }
        return workspace.resolveSubmission(conversation.code?.workspaces, mode: conversation.code?.mode) != nil
    }

    var codeStatusKey: CodeStatusKey {
        let workspace = codeWorkspace
        return CodeStatusKey(
            target: codeApprovalTarget,
            environmentIds: workspace?.required == true ? workspace?.environments.map(\.id) ?? [] : []
        )
    }

    /// Reads each needed machine's status once; the chooser asks again on refresh.
    func loadCodeStatuses(_ ids: [String]? = nil, force: Bool = false) async {
        let target = codeApprovalTarget
        let ids = ids ?? codeStatusKey.environmentIds
        for id in ids where force || codeStatuses[id] == nil || codeStatuses[id]?.isLoading == true {
            guard !Task.isCancelled else { return }
            codeStatuses[id] = CodeEnvironmentStatusSnapshot(status: codeStatuses[id]?.status, isLoading: true)
            let snapshot: CodeEnvironmentStatusSnapshot
            do {
                snapshot = CodeEnvironmentStatusSnapshot(status: try await repository.codeEnvironmentStatus(id: id))
            } catch {
                if error.isUnauthorized { await onUnauthorized(); return }
                // A read cut short by a newer loader is not an answer: the next one asks again.
                if error is CancellationError || Task.isCancelled {
                    if target == codeApprovalTarget, codeStatuses[id]?.isLoading == true { codeStatuses[id] = nil }
                    return
                }
                snapshot = CodeEnvironmentStatusSnapshot(isError: true)
            }
            guard target == codeApprovalTarget else { return }
            codeStatuses[id] = snapshot
        }
    }

    /// The web's `selectWorkspace`: a draft choice, sent with the next message.
    func selectCodeWorkspace(_ selection: CodeWorkspaceSelection) {
        guard let workspace = codeWorkspace, !workspace.locked else { return }
        var code = conversation.code ?? ConversationCodeDecision()
        code.environmentMode = CodeEnvironmentMode.attached.rawValue
        code.workspaces = CodeWorkspaceRules.pick(selection, current: conversation.code?.workspaces, derivation: workspace)
        conversation.code = code
        let owners = Array(workspace.preferenceAgentIds[selection.environmentId] ?? [])
        Task { await repository.rememberCodeWorkspace(selection, agentIds: owners) }
    }

    /// The web's `selectWithoutAttached`: this chat runs without files or commands.
    func selectWithoutCodeWorkspace() {
        guard let workspace = codeWorkspace, !workspace.locked else { return }
        var code = conversation.code ?? ConversationCodeDecision()
        code.environmentMode = CodeEnvironmentMode.withoutAttached.rawValue
        code.workspaces = nil
        conversation.code = code
    }

    /// Folds a sent decision into the chat (`withSubmittedCodeDecision`): the
    /// server seals it, so the chat carries it from the moment it is sent.
    func recordSubmittedCodeDecision(_ submission: CodeWorkspaceSubmission?) {
        guard let submission else { return }
        let mode = submission.mode ?? (submission.workspaces?.isEmpty == false ? .attached : nil)
        guard let mode else { return }
        var code = conversation.code ?? ConversationCodeDecision()
        code.environmentMode = mode.rawValue
        code.workspaces = submission.workspaces
        conversation.code = code
    }
}

/// The composer chip for the chat's code workspace (the web's `CodeWorkspaceMenu`).
struct CodeWorkspaceControl: View {
    let workspace: CodeWorkspaceDerivation?
    let isDisabled: Bool
    let onOpen: () -> Void

    var body: some View {
        if let workspace, workspace.visible {
            Button(action: onOpen) {
                HStack(spacing: 4) {
                    Image(systemName: Self.icon(workspace.state)).imageScale(.small)
                    Text(Self.label(workspace)).lineLimit(1)
                }
                .font(.subheadline)
                .foregroundStyle(Self.needsAttention(workspace.state) ? AnyShapeStyle(Color.orange) : AnyShapeStyle(HierarchicalShapeStyle.secondary))
                .padding(.horizontal, 10)
                .frame(height: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(isDisabled)
            .accessibilityLabel("Code workspace: \(Self.label(workspace))")
            .accessibilityIdentifier("code-workspace")
        }
    }

    /// The web's chip label: the sole workspace, a count, or the state.
    static func label(_ workspace: CodeWorkspaceDerivation) -> String {
        if workspace.state == .withoutAttached { return "No workspace" }
        if workspace.environments.count == 1, let only = workspace.environments.first,
           let selected = only.selected,
           let descriptor = only.workspaces.first(where: { $0.id == selected.workspaceId }) {
            return descriptor.displayName
        }
        if workspace.state == .ready { return "\(workspace.selections?.count ?? 0) code workspaces" }
        return stateLabel(workspace.state)
    }

    static func stateLabel(_ state: CodeWorkspaceState) -> String {
        switch state {
        case .notRequired, .ready: "Code workspace"
        case .loading: "Loading workspace…"
        case .choose, .relocatable: "Choose workspace"
        case .missing: "Workspace missing"
        case .unavailable: "Workspace unavailable"
        case .unsupported: "Update worker for workspaces"
        case .withoutAttached: "No workspace"
        }
    }

    static func needsAttention(_ state: CodeWorkspaceState) -> Bool {
        [.choose, .missing, .unavailable, .unsupported, .relocatable].contains(state)
    }

    static func icon(_ state: CodeWorkspaceState) -> String {
        switch state {
        case .withoutAttached: "folder.badge.minus"
        case .missing, .unavailable, .unsupported: "exclamationmark.triangle"
        default: "folder"
        }
    }
}

/// The workspace chooser: one section per machine the chat's agents need.
struct CodeWorkspaceSheet: View {
    let model: ChatModel
    @Environment(\.dismiss) private var dismiss
    /// A machine the reader may choose that no agent runs on yet.
    @State private var chosenMachineID: String?

    var body: some View {
        NavigationStack {
            Form {
                if let workspace = model.codeWorkspace {
                    content(workspace)
                }
            }
            .navigationTitle("Code workspace")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        Task {
                            let ids = (model.codeWorkspace?.environments.map(\.id) ?? []) + [chosenMachineID].compactMap { $0 }
                            await model.loadCodeStatuses(ids, force: true)
                        }
                    } label: {
                        Label("Refresh", systemImage: "arrow.clockwise")
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func content(_ workspace: CodeWorkspaceDerivation) -> some View {
        if workspace.environments.count > 1 || workspace.environments.contains(where: { ($0.requiredBy?.count ?? 0) > 1 }) {
            Section {
                Text("Every coding agent in this chat needs a workspace, including subagents.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        if let machines = workspace.machineOptions, !machines.isEmpty, !workspace.locked {
            Section("Machine") {
                ForEach(machines) { machine in
                    let inUse = workspace.environments.contains { $0.id == machine.id }
                    Button {
                        chosenMachineID = inUse ? nil : machine.id
                        if !inUse { Task { await model.loadCodeStatuses([machine.id]) } }
                    } label: {
                        row(machine.name ?? machine.id, selected: inUse || chosenMachineID == machine.id)
                    }
                }
            }
        }
        ForEach(workspace.environments) { result in
            Section {
                switch result.state {
                case .loading:
                    ProgressView()
                case .unavailable, .unsupported, .missing:
                    Text(CodeWorkspaceControl.stateLabel(result.state)).foregroundStyle(.secondary)
                    workspaceRows(result.environment, result.workspaces, picked: pickedID(result, workspace), locked: workspace.locked)
                default:
                    workspaceRows(result.environment, result.workspaces, picked: pickedID(result, workspace), locked: workspace.locked)
                }
            } header: {
                Text(result.environment.name ?? result.environment.id)
            } footer: {
                if let owners = result.requiredBy?.map({ $0.name ?? $0.id }), !owners.isEmpty {
                    Text("Used by \(owners.joined(separator: ", "))")
                }
            }
        }
        if let id = chosenMachineID, !workspace.environments.contains(where: { $0.id == id }),
           let machine = workspace.machineOptions?.first(where: { $0.id == id }) {
            Section(machine.name ?? machine.id) {
                let snapshot = model.codeStatuses[id]
                if snapshot == nil || snapshot?.isLoading == true {
                    ProgressView()
                } else if let status = snapshot?.status, status.status == .ready, status.operations != nil,
                          let workspaces = status.workspaces, !workspaces.isEmpty {
                    workspaceRows(machine, workspaces, picked: nil, locked: workspace.locked)
                } else {
                    Text("Workspace unavailable").foregroundStyle(.secondary)
                }
            }
        }
        if workspace.supportsEnvironmentDecisions, !workspace.locked {
            Section {
                Button {
                    model.selectWithoutCodeWorkspace()
                    dismiss()
                } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("No workspace").foregroundStyle(.primary)
                            Text("Chat without files or commands").font(.footnote).foregroundStyle(.secondary)
                        }
                        Spacer()
                        if workspace.mode == .withoutAttached {
                            Image(systemName: "checkmark").foregroundStyle(.tint)
                        }
                    }
                }
            }
        }
        if workspace.locked, workspace.transition == nil {
            Section {
                Text(workspace.state == .withoutAttached
                    ? "Chat without files or commands"
                    : "Reconnect or restore this workspace, or start a new chat.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
    }

    /// A workspace reads as chosen only while the chat is attached, as the web's menu shows it.
    private func pickedID(_ result: CodeWorkspaceEnvironmentResult, _ workspace: CodeWorkspaceDerivation) -> String? {
        workspace.mode == .attached ? result.selected?.workspaceId : nil
    }

    @ViewBuilder
    private func workspaceRows(_ environment: PublicCodeEnvironment, _ workspaces: [CodeWorkspaceDescriptor], picked: String?, locked: Bool) -> some View {
        ForEach(workspaces) { descriptor in
            Button {
                model.selectCodeWorkspace(CodeWorkspaceSelection(environmentId: environment.id, workspaceId: descriptor.id))
                chosenMachineID = nil
            } label: {
                row(descriptor.displayName, selected: descriptor.id == picked)
            }
            .disabled(locked)
        }
    }

    private func row(_ title: String, selected: Bool) -> some View {
        HStack {
            Text(title).foregroundStyle(.primary)
            Spacer()
            if selected {
                Image(systemName: "checkmark").foregroundStyle(.tint)
            }
        }
        .contentShape(Rectangle())
    }
}
