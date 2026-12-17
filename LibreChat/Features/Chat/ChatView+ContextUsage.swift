import LibreChatDomain
import SwiftUI

/// What the context limit depends on: the target without its branch pointer,
/// which moves every turn.
struct ContextLimitKey: Hashable {
    let conversationID: ConversationID
    let target: ConversationTarget?
    let model: String?
    let maxContextTokens: Double?
    /// A server policy refresh rereads the meter settings.
    let policyRevision: Date?
}

/// Reads the chat's messages in its own body, so typing in the composer does
/// not rebuild the usage index.
struct ContextUsageMeter: View {
    let model: ChatModel
    let settings: ContextUsageSettings?
    let limit: Int?
    let onOpen: () -> Void

    var body: some View {
        ZStack {
            if let view = Self.view(model: model, settings: settings, limit: limit) {
                ContextUsageGauge(view: view, action: onOpen)
            }
        }
    }

    /// The web's context meter for the viewed branch; nil while the deployment
    /// config is unread, when it hid the meter, or before any tokens.
    static func view(model: ChatModel, settings: ContextUsageSettings?, limit: Int?) -> TokenUsageView? {
        guard settings != nil else { return nil }
        var inputs = TokenUsageInputs(
            index: TokenUsageIndex(messages: model.messages),
            tailID: model.selectedBranchTail?.id.rawValue,
            maxContextTokens: limit
        )
        inputs.isSubmitting = model.isStreaming
        if model.isStreaming, let generation = model.generationSnapshot {
            let live = generation.liveUsage
            // The web binds a turn's usage to the row it renders: the
            // optimistic reply and its user message until history reloads.
            let responseID = (model.optimisticAssistantID ?? generation.response?.id)?.rawValue
            let rendered = responseID.flatMap { id in model.messages.first { $0.id.rawValue == id } }
            if var snapshot = live.snapshot {
                snapshot.responseMessageID = responseID
                snapshot.anchorMessageID = rendered?.parentMessageID?.rawValue ?? snapshot.anchorMessageID
                inputs.liveSnapshot = snapshot
            }
            inputs.activeResponseID = responseID
            inputs.turnInProgress = responseID != nil && responseID == inputs.tailID
            inputs.pendingUsage = live.pendingUsage
            inputs.liveTokens = live.liveTokens
        }
        let view = TokenUsageView(inputs)
        return view.usedTokens > 0 ? view : nil
    }
}

/// The card, deriving its figures in its own body for the same reason.
private struct ContextUsageCard: View {
    let model: ChatModel
    let settings: ContextUsageSettings?
    let limit: Int?
    let compact: ContextCompactAction?

    var body: some View {
        if let settings, let view = ContextUsageMeter.view(model: model, settings: settings, limit: limit) {
            ContextUsageSheet(view: view, settings: settings, compact: compact)
                .presentationDetents([.medium, .large])
        }
    }
}

extension ChatView {
    var contextLimitKey: ContextLimitKey {
        ContextLimitKey(
            conversationID: model.conversation.id,
            target: model.thinkingTarget,
            model: model.conversation.model,
            maxContextTokens: model.conversation.effectiveContextTokens,
            policyRevision: serverPolicyRevision()
        )
    }

    /// The composer's ring and its card. The meter stays mounted while the
    /// ring is hidden so the limit loads ahead of the first reply.
    var contextUsageControl: some View {
        ContextUsageMeter(model: model, settings: contextUsageSettings, limit: contextLimit) {
            isShowingContextUsage = true
        }
        .task(id: contextLimitKey) {
            contextUsageSettings = await repository.contextUsageSettings()
            guard contextUsageSettings != nil else { return }
            let conversation = model.conversation
            contextLimit = nil
            let limit = await repository.contextLimit(for: conversation)
            guard !Task.isCancelled else { return }
            contextLimit = limit
        }
        .sheet(isPresented: $isShowingContextUsage) {
            ContextUsageCard(model: model, settings: contextUsageSettings, limit: contextLimit, compact: contextCompactAction)
        }
    }

    /// The card's compaction button, mirroring the conversation menu's item.
    private var contextCompactAction: ContextCompactAction? {
        let support = compactionSupport()
        if model.isStreaming {
            guard support.queued, let createdAt = model.compactableGenerationCreatedAt else { return nil }
            return ContextCompactAction(
                queuesIntoReply: true,
                isQueued: queuedCompactionCreatedAt == createdAt,
                isEnabled: !isOffline()
            ) {
                Task { await queueCompaction(generationCreatedAt: createdAt) }
            }
        }
        guard support.idle, model.compactionLeaf != nil else { return nil }
        return ContextCompactAction(queuesIntoReply: false, isQueued: false, isEnabled: !isOffline()) {
            Task { await model.compactConversation() }
        }
    }
}
