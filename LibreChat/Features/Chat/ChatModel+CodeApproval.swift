import LibreChatDomain
import LibreChatProtocol
import SwiftUI

/// What the approval mode reads; a change re-derives it.
struct CodeApprovalKey: Hashable {
    let conversationID: ConversationID
    let target: ConversationTarget?
    let code: ConversationCodeDecision?
}

extension ChatModel {
    var codeApprovalKey: CodeApprovalKey {
        CodeApprovalKey(conversationID: conversation.id, target: thinkingTarget, code: conversation.code)
    }

    /// The mode a send carries (`resolveTurnCode`): the chat's pick while
    /// policy offers it, else the gated fallback.
    var submittedCodeApprovalMode: CodeApprovalMode? {
        guard codeApprovalTarget == thinkingTarget else { return nil }
        return codeApproval.submitted(
            requested: conversation.code?.approvalMode,
            withoutAttached: conversation.code?.isWithoutAttached == true
        )
    }

    func loadCodeApproval() async {
        let conversation = conversation
        let target = thinkingTarget
        if target != codeApprovalTarget {
            // The previous target's mode must not stay usable while this one resolves.
            codeApproval = CodeApprovalState()
            codeApprovalTarget = nil
        }
        let state = await repository.codeApprovalState(for: conversation)
        guard !Task.isCancelled, conversation.id == self.conversation.id, target == thinkingTarget else { return }
        codeApproval = state
        codeApprovalTarget = target
    }

    /// The web's `selectMode`: recorded on the chat at once and, for a saved
    /// chat, stored on the server so a response already running follows it.
    func selectCodeApprovalMode(_ mode: CodeApprovalMode) {
        guard codeApproval.modes.contains(mode) else { return }
        var code = conversation.code ?? ConversationCodeDecision()
        code.approvalMode = mode
        conversation.code = code
        codeApproval.selected = mode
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
