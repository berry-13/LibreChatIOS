import LibreChatDomain
import SwiftUI

extension ChatView {
    /// The web's "Compact context": summarizes the chat so far, or, while a
    /// reply runs, queues compaction at its next safe point.
    @ViewBuilder
    var compactionMenuItem: some View {
        let support = compactionSupport()
        if model.isStreaming {
            if support.queued, let createdAt = model.compactableGenerationCreatedAt {
                Button {
                    Task { await queueCompaction(generationCreatedAt: createdAt) }
                } label: {
                    Label("Compact context", systemImage: "rectangle.compress.vertical")
                }
                .disabled(isOffline() || queuedCompactionCreatedAt == createdAt)
                .accessibilityHint("Summarizes older messages when the reply allows it, without interrupting it.")
            }
        } else if support.idle, model.compactionLeaf != nil {
            Button {
                Task { await model.compactConversation() }
            } label: {
                Label("Compact context", systemImage: "rectangle.compress.vertical")
            }
            .disabled(isOffline())
            .accessibilityHint(
                "Replaces the conversation so far with a summary. Earlier messages stay visible here but are no longer sent to the model."
            )
        }
    }

    func queueCompaction(generationCreatedAt: Int64) async {
        do {
            try await repository.queueCompaction(
                conversationID: model.conversation.id,
                generationCreatedAt: generationCreatedAt
            )
            queuedCompactionCreatedAt = generationCreatedAt
            model.transientNotice = "Compaction queued"
        } catch {
            if error.isUnauthorized {
                await onUnauthorized()
            } else {
                model.transientNotice = "Older messages cannot be summarized now. Try again after the reply is finished."
            }
        }
    }
}
