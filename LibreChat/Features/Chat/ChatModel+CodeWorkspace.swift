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
        inputs.recoveryPending = codeDecisionRecovery?.conversationID == conversation.id
        inputs.replacingDecision = isReplacingCodeDecision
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
        guard codeComparisonAgentID == comparison?.target.agentID else { return false }
        if comparison?.target.agentID != nil, codeContextPendingTarget != nil { return false }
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
    /// A new workspace keeps the machine's checkout unless the reader picked
    /// `auto`, which clears it.
    func selectCodeWorkspace(_ selection: CodeWorkspaceSelection, inheritCheckout: Bool = true) {
        guard let workspace = codeWorkspace, !workspace.locked else { return }
        var selection = selection
        if inheritCheckout, selection.checkout == nil {
            selection.checkout = workspace.environments.first { $0.id == selection.environmentId }?.selected?.checkout
        }
        var code = conversation.code ?? ConversationCodeDecision()
        code.environmentMode = CodeEnvironmentMode.attached.rawValue
        code.workspaces = CodeWorkspaceRules.pick(selection, current: conversation.code?.workspaces, derivation: workspace, inheritCheckout: inheritCheckout)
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

/// A saved decision change whose result the client could not confirm.
struct CodeDecisionRecovery: Equatable {
    let conversationID: ConversationID
    /// The decision the chat held when the change was attempted.
    let attempted: ConversationCodeDecision
    var failed: Bool
}

extension ChatModel {
    /// Picks made for the current transition; another chat's start empty.
    var codeTransitionChoices: [String: CodeWorkspaceSelection] {
        codeMoveChoices?.conversationID == conversation.id ? codeMoveChoices?.workspaces ?? [:] : [:]
    }

    func chooseTransitionWorkspace(_ selection: CodeWorkspaceSelection) {
        var choices = codeTransitionChoices
        choices[selection.environmentId] = selection
        codeMoveChoices = (conversation.id, choices)
    }

    /// Replaces the sealed decision whole (`applyMove`): `to` empty detaches.
    func applyCodeTransition(_ transition: CodeWorkspaceTransition, to: [CodeWorkspaceSelection]) {
        guard !isReplacingCodeDecision, !isStreaming, let workspace = codeWorkspace else { return }
        let conversationID = conversation.id
        let attempted = conversation.code ?? ConversationCodeDecision()
        isReplacingCodeDecision = true
        Task {
            defer { isReplacingCodeDecision = false }
            do {
                let decided = try await repository.replaceCodeDecision(conversationID: conversationID, from: transition.from, to: to)
                guard conversation.id == conversationID else { return }
                var code = conversation.code ?? ConversationCodeDecision()
                code.environmentMode = decided.codeEnvironmentMode.rawValue
                code.workspaces = decided.codeWorkspaces
                conversation.code = code
                codeMoveChoices = nil
                for selection in to {
                    let owners = Array(workspace.preferenceAgentIds[selection.environmentId] ?? [])
                    await repository.rememberCodeWorkspace(selection, agentIds: owners)
                }
            } catch {
                if error.isUnauthorized { await onUnauthorized(); return }
                errorMessage = Self.codeTransitionErrorMessage(error)
                // A conflict or a lost reply does not say which decision the server holds.
                let status = Self.codeTransitionStatus(error)
                if Self.codeTransitionReason(error) == "locked" || (status ?? 500) >= 500 {
                    await reconcileCodeDecision(CodeDecisionRecovery(conversationID: conversationID, attempted: attempted, failed: false))
                }
            }
        }
    }

    /// Reads the decision the server holds after an unconfirmed change, and
    /// keeps sending paused until that read succeeds.
    func reconcileCodeDecision(_ recovery: CodeDecisionRecovery? = nil) async {
        guard var recovery = recovery ?? codeDecisionRecovery else { return }
        recovery.failed = false
        codeDecisionRecovery = recovery
        do {
            let persisted = try await repository.conversation(id: recovery.conversationID)
            guard codeDecisionRecovery == recovery else { return }
            if conversation.id == recovery.conversationID,
               conversation.code?.mode == recovery.attempted.mode,
               conversation.code?.workspaces ?? [] == recovery.attempted.workspaces ?? [] {
                var code = conversation.code ?? ConversationCodeDecision()
                code.environmentMode = persisted.code?.environmentMode
                code.workspaces = persisted.code?.workspaces
                conversation.code = code
            }
            codeDecisionRecovery = nil
        } catch {
            if error.isUnauthorized { await onUnauthorized(); return }
            guard codeDecisionRecovery == recovery else { return }
            recovery.failed = true
            codeDecisionRecovery = recovery
        }
    }

    private static func codeTransitionReason(_ error: Error) -> String? {
        if case let LibreChatProtocolError.generationConflict(details) = error { return details.reason }
        return nil
    }

    private static func codeTransitionStatus(_ error: Error) -> Int? {
        switch error {
        case LibreChatProtocolError.generationConflict: 409
        case let LibreChatProtocolError.httpStatus(status, _, _): status
        case LibreChatProtocolError.serverNotReady: 503
        default: nil
        }
    }

    /// `transitionErrorKey`: conflicts refresh the decision; definitive
    /// refusals keep their own explanation.
    static func codeTransitionErrorMessage(_ error: Error) -> String {
        switch codeTransitionReason(error) {
        case "locked": return "This chat's workspace changed elsewhere. Review its current workspace and try again."
        case "invalid": return "The workspace selection is invalid; select an available workspace."
        case "missing": return "The selected workspace is no longer registered. Restore it on the attached machine, choose a replacement if recovery is available, or start a new chat."
        case "required": return "Choose an attached workspace before sending."
        case "unsupported": return "The worker does not support workspace selection."
        case "worker_unavailable": return "The machine is unavailable; reconnect or choose another environment."
        default: break
        }
        if codeTransitionStatus(error) == 409 {
            return "Wait for the current response to finish before changing this chat's workspace."
        }
        return "Couldn't update this chat's workspace. Try again."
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
                    Image(systemName: workspace.transition?.kind == .move && workspace.transition?.offersMove == true
                        ? "arrow.triangle.2.circlepath"
                        : Self.icon(workspace.state)).imageScale(.small)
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
        // Only a move renames the control: it replaces the machine the chat runs on.
        if let transition = workspace.transition, transition.kind == .move, transition.offersMove {
            return transition.text.label
        }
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
                if let recovery = model.codeDecisionRecovery, recovery.conversationID == model.conversation.id {
                    Section {
                        Text(recovery.failed
                            ? "Couldn't confirm this chat's workspace decision. Sending stays paused until you retry successfully or reload."
                            : "Confirming this chat's workspace decision…")
                            .foregroundStyle(.secondary)
                        Button("Retry workspace check") { Task { await model.reconcileCodeDecision() } }
                            .disabled(!recovery.failed)
                    }
                } else if let workspace = model.codeWorkspace {
                    if let transition = workspace.transition {
                        transitionContent(transition)
                    } else {
                        content(workspace)
                    }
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

    /// A saved chat's explicit move, attach or detach (the web's transition menu).
    @ViewBuilder
    private func transitionContent(_ transition: CodeWorkspaceTransition) -> some View {
        let text = transition.text
        let choices = model.codeTransitionChoices
        let busy = model.isReplacingCodeDecision || model.isStreaming
        Section {
            Text(text.info).font(.footnote).foregroundStyle(.secondary)
        } header: {
            Text(text.label)
        }
        ForEach(transition.targets) { target in
            Section {
                if target.workspaces.isEmpty {
                    Text("Workspace unavailable").foregroundStyle(.secondary)
                }
                let names = target.workspaces.map(\.displayName)
                let checkout = CodeWorkspaceRules.transitionCheckout(transition, target: target, choices: choices)
                ForEach(target.workspaces) { descriptor in
                    let chosen = CodeWorkspaceRules.chosenWorkspaceId(target, choices: choices) == descriptor.id
                    Button {
                        model.chooseTransitionWorkspace(CodeWorkspaceSelection(
                            environmentId: target.id,
                            workspaceId: descriptor.id,
                            checkout: checkout ?? nil
                        ))
                    } label: {
                        row(descriptor, names: names, selected: chosen)
                    }
                    // A move names its checkout outright; only an override can return to Auto.
                    if chosen, target.environment.configSchema?.workspaces?.allowCheckoutSelection == true {
                        ForEach(CodeCheckoutMode.options(for: descriptor, includeAuto: false)) { mode in
                            Button {
                                model.chooseTransitionWorkspace(CodeWorkspaceSelection(
                                    environmentId: target.id,
                                    workspaceId: descriptor.id,
                                    checkout: mode.checkout
                                ))
                            } label: {
                                checkoutRow(mode, selected: (checkout ?? nil) == mode.checkout)
                            }
                        }
                    }
                }
            } header: {
                Text(target.environment.name ?? target.environment.id)
            } footer: {
                if let owners = target.requiredBy?.map({ $0.name ?? $0.id }), !owners.isEmpty {
                    Text("Used by \(owners.joined(separator: ", "))")
                }
            }
        }
        Section {
            if transition.offersMove {
                let proposal = CodeWorkspaceRules.transitionProposal(transition, choices: choices)
                Button(text.label) {
                    if let proposal {
                        model.applyCodeTransition(transition, to: proposal)
                        dismiss()
                    }
                }
                .disabled(proposal == nil || busy)
            }
            if transition.detachable {
                Button {
                    model.applyCodeTransition(transition, to: [])
                    dismiss()
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Continue without workspace")
                        Text("Keep chatting without files or commands on the attached machine.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
                .disabled(busy)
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
                    workspaceRows(result.environment, result.workspaces, picked: picked(result, workspace), locked: workspace.locked)
                default:
                    workspaceRows(result.environment, result.workspaces, picked: picked(result, workspace), locked: workspace.locked)
                }
            } header: {
                Text(result.environment.name ?? result.environment.id)
            } footer: {
                VStack(alignment: .leading, spacing: 4) {
                    if let owners = result.requiredBy?.map({ $0.name ?? $0.id }), !owners.isEmpty {
                        Text("Used by \(owners.joined(separator: ", "))")
                    }
                    if workspace.mode == .attached, CodeWorkspaceRules.showsLinkedWorktrees(result) {
                        Text("Linked worktrees: commands in .worktrees/<name> use that worktree's execution lane. This does not create a worktree.")
                    }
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
    private func picked(_ result: CodeWorkspaceEnvironmentResult, _ workspace: CodeWorkspaceDerivation) -> CodeWorkspaceSelection? {
        workspace.mode == .attached ? result.selected : nil
    }

    @ViewBuilder
    private func workspaceRows(_ environment: PublicCodeEnvironment, _ workspaces: [CodeWorkspaceDescriptor], picked: CodeWorkspaceSelection?, locked: Bool) -> some View {
        let names = workspaces.map(\.displayName)
        ForEach(workspaces) { descriptor in
            let selected = descriptor.id == picked?.workspaceId
            Button {
                model.selectCodeWorkspace(CodeWorkspaceSelection(environmentId: environment.id, workspaceId: descriptor.id))
                chosenMachineID = nil
            } label: {
                row(descriptor, names: names, selected: selected)
            }
            .disabled(locked)
            if selected, let picked {
                checkoutRows(environment, descriptor, picked: picked, locked: locked)
            }
        }
    }

    /// The chosen workspace's checkout (the web's checkout chip): editable
    /// before the first turn where the machine allows it, else shown when it
    /// says something.
    @ViewBuilder
    private func checkoutRows(_ environment: PublicCodeEnvironment, _ descriptor: CodeWorkspaceDescriptor, picked: CodeWorkspaceSelection, locked: Bool) -> some View {
        let current = CodeCheckoutMode(picked.checkout)
        let editable = !locked && environment.configSchema?.workspaces?.allowCheckoutSelection == true
        if editable {
            ForEach(CodeCheckoutMode.options(for: descriptor, includeAuto: true)) { mode in
                Button {
                    model.selectCodeWorkspace(
                        CodeWorkspaceSelection(environmentId: environment.id, workspaceId: descriptor.id, checkout: mode.checkout),
                        inheritCheckout: false
                    )
                } label: {
                    checkoutRow(mode, selected: mode == current)
                }
            }
        } else if descriptor.supportsWorktree || picked.checkout != nil {
            LabeledContent("Checkout mode", value: current == .auto ? "Auto checkout" : current.title)
                .font(.subheadline)
                .padding(.leading, 24)
        }
    }

    private func checkoutRow(_ mode: CodeCheckoutMode, selected: Bool) -> some View {
        HStack(alignment: .top) {
            Image(systemName: mode.systemImage).foregroundStyle(.secondary).frame(width: 20)
            VStack(alignment: .leading, spacing: 2) {
                Text(mode.title).font(.subheadline).foregroundStyle(.primary)
                Text(mode.info).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if selected {
                Image(systemName: "checkmark").foregroundStyle(.tint)
            }
        }
        .padding(.leading, 24)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Checkout mode: \(mode.title)")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    /// A workspace row with the repository and branch its checkout reports;
    /// a sibling with the same name keeps its id visible.
    private func row(_ descriptor: CodeWorkspaceDescriptor, names: [String], selected: Bool) -> some View {
        let shared = names.filter { $0 == descriptor.displayName }.count > 1
        let source = [descriptor.environment?.repo, descriptor.environment?.ref, shared ? descriptor.id : nil]
            .compactMap { $0 }
            .filter { !$0.isEmpty }
            .joined(separator: " · ")
        return HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(descriptor.displayName).foregroundStyle(.primary)
                if !source.isEmpty {
                    Text(source).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            Spacer()
            if selected {
                Image(systemName: "checkmark").foregroundStyle(.tint)
            }
        }
        .contentShape(Rectangle())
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
