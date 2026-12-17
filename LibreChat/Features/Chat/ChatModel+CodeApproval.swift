import LibreChatDomain
import LibreChatProtocol
import SwiftUI

/// What the code context is loaded for; the chat's own picks re-derive it without a reload.
struct CodeApprovalKey: Hashable {
    let conversationID: ConversationID
    let target: ConversationTarget?
    let addedAgentID: String?
}

extension ChatModel {
    var codeApprovalKey: CodeApprovalKey {
        CodeApprovalKey(conversationID: conversation.id, target: thinkingTarget, addedAgentID: comparison?.target.agentID)
    }

    /// The approval mode the composer offers, from the mode the workspace
    /// derivation resolved (`resolveCodeApprovalModes`).
    var codeApproval: CodeApprovalState {
        guard let context = codeContext, codeApprovalTarget == thinkingTarget else { return CodeApprovalState() }
        return CodeApprovalRules.state(
            isAgentsEndpoint: true,
            decision: conversation.code,
            config: context.config,
            reachable: context.reachable,
            preferred: context.preferredApprovalMode,
            environmentMode: codeWorkspace?.mode
        )
    }

    /// The mode a send carries (`resolveTurnCode`): the chat's pick while
    /// policy offers it, else the gated fallback; a turn without an attached
    /// workspace carries `ask`.
    var submittedCodeApprovalMode: CodeApprovalMode? {
        guard codeApprovalTarget == thinkingTarget else { return nil }
        let mode = codeWorkspaceSubmission?.mode ?? conversation.code?.mode
        return codeApproval.submitted(
            requested: conversation.code?.approvalMode,
            withoutAttached: mode == .withoutAttached
        )
    }

    func loadCodeApproval() async {
        let conversation = conversation
        let target = thinkingTarget
        let addedID = comparison?.target.agentID
        if target != codeApprovalTarget || addedID != codeComparisonAgentID {
            // The previous target's controls must not stay usable while this one resolves.
            codeContext = nil
            codeApprovalTarget = nil
            codeStatuses = [:]
            codeContextPendingTarget = target
        }
        let context = await repository.codeComposerContext(for: conversation, addedAgentID: addedID)
        guard !Task.isCancelled, conversation.id == self.conversation.id, target == thinkingTarget,
              addedID == comparison?.target.agentID else { return }
        codeComparisonAgentID = addedID
        codeContext = context
        codeApprovalTarget = target
        codeContextPendingTarget = nil
    }

    /// The web's `selectMode`: recorded on the chat at once and, for a saved
    /// chat, stored on the server so a response already running follows it.
    func selectCodeApprovalMode(_ mode: CodeApprovalMode) {
        guard codeApproval.modes.contains(mode) else { return }
        var code = conversation.code ?? ConversationCodeDecision()
        code.approvalMode = mode
        conversation.code = code
        let conversationID = conversation.id
        let previous = codeApprovalSave
        codeApprovalSave = Task {
            await previous?.value
            await repository.rememberCodeApprovalMode(mode)
            // A draft carries its pick with its first message instead.
            guard !conversationID.isLocalDraft else { return }
            do {
                try await repository.setCodeApprovalMode(mode, conversationID: conversationID)
            } catch {
                if error.isUnauthorized { await onUnauthorized(); return }
                // A chat whose first save has not landed keeps the pick for its next message.
                if case LibreChatProtocolError.httpStatus(404, _, _) = error { return }
                errorMessage = "The approval mode couldn't be saved."
            }
        }
    }
}

/// The composer chip for the code approval mode (the web's `CodeApprovalMenu`).
struct CodeApprovalControl: View {
    let state: CodeApprovalState
    let isDisabled: Bool
    let onPick: (CodeApprovalMode) -> Void

    var body: some View {
        if state.available, let selected = state.selected {
            Menu {
                Section("Approval mode") {
                    ForEach(state.modes, id: \.self) { mode in
                        Button {
                            onPick(mode)
                        } label: {
                            Label {
                                Text(mode.label)
                                Text(mode.detail)
                            } icon: {
                                Image(systemName: mode == selected ? "checkmark" : Self.icon(mode))
                            }
                        }
                    }
                }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: Self.icon(selected)).imageScale(.small)
                    Text(selected.label).lineLimit(1)
                    Image(systemName: "chevron.down")
                        .font(.caption2.weight(.semibold))
                        .opacity(0.6)
                }
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 10)
                .frame(height: 44)
                .contentShape(Rectangle())
            }
            .disabled(isDisabled)
            .accessibilityLabel("Approval mode: \(selected.label)")
            .accessibilityIdentifier("code-approval-mode")
        }
    }

    /// Escalates with what each mode permits: a question, a pen, a prompt.
    static func icon(_ mode: CodeApprovalMode) -> String {
        switch mode {
        case .ask: "questionmark.circle"
        case .acceptEdits: "pencil"
        case .fullAccess: "apple.terminal"
        }
    }
}
