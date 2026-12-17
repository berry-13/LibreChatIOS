import LibreChatDomain
import LibreChatProtocol
import SwiftUI

extension ChatView {
    /// The web's playground mode: while it is on, each saved message offers
    /// "Add message below" and the composer gives way, as chatting resumes
    /// only after leaving it.
    @ViewBuilder
    var playgroundMenuItem: some View {
        if canUsePlayground(), !model.conversation.id.isLocalDraft, !model.conversation.isTemporaryConversation {
            Button {
                Task { await togglePlayground() }
            } label: {
                Label(
                    isPlaygroundActive ? "Exit playground" : "Playground mode",
                    systemImage: isPlaygroundActive ? "xmark.circle" : "text.badge.plus"
                )
            }
            .disabled(!isPlaygroundActive && (isOffline() || model.isStreaming))
        }
    }

    var playgroundBar: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Playground mode").font(.subheadline.weight(.semibold))
                Text("Edit or add messages above. Exit playground to chat.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            Button("Exit") { isPlaygroundActive = false }
                .buttonStyle(.bordered)
                .accessibilityLabel("Exit playground")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(.bar)
    }

    func playgroundInsertAction(for message: ChatMessage) -> (() -> Void)? {
        guard isPlaygroundActive, !model.isStreaming, !model.isMutatingMessage,
              !message.id.rawValue.hasPrefix("local-"),
              !playgroundCovered.contains(message.id.rawValue) else { return nil }
        return { playgroundInsertSelection = PlaygroundInsertSelection(parentMessageID: message.id) }
    }

    /// Who an inserted assistant message is from: the chat's model, or its agent.
    var playgroundSelection: PlaygroundInsertDTO.Selection? {
        guard let target = model.conversation.target, !target.endpoint.isEmpty else { return nil }
        let selected = target.endpoint == "agents" ? target.agentID : target.model
        guard let selected, !selected.isEmpty else { return nil }
        return PlaygroundInsertDTO.Selection(endpoint: target.endpoint, model: selected, spec: target.spec)
    }

    func togglePlayground() async {
        if isPlaygroundActive {
            isPlaygroundActive = false
            return
        }
        do {
            let state = try await repository.playgroundState(conversationID: model.conversation.id)
            if let reason = state.reason {
                model.errorMessage = PlaygroundRefusal.message(for: reason)
                return
            }
            playgroundCovered = Set(state.covered)
            isPlaygroundActive = true
        } catch {
            if error.isUnauthorized {
                await onUnauthorized()
            } else {
                model.errorMessage = "Playground mode is not available for this chat."
            }
        }
    }

    /// Reloads the history the insert re-parented, and the summary coverage.
    func playgroundInsertSaved() async {
        // The insert re-parents the chosen message's replies under the new
        // one, which drops the old parent-to-reply selection. Refocus the
        // branch that was on screen so the next send extends it.
        let visibleTail = model.selectedBranchTail?.id
        await model.reload()
        if let visibleTail, let focused = model.messageTree.selections(focusing: visibleTail) {
            model.branchSelection.merge(focused) { _, focused in focused }
        }
        if let state = try? await repository.playgroundState(conversationID: model.conversation.id) {
            playgroundCovered = Set(state.covered)
        }
    }
}
