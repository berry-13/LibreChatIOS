import Foundation
import LibreChatDomain
import LibreChatProtocol

extension ChatModel {
    /// The message an idle compaction would summarize up to: the selected
    /// branch's confirmed leaf, unless it is itself a compaction summary.
    var compactionLeaf: ChatMessage? {
        guard !isStreaming, state == .loaded, !conversation.id.isLocalDraft,
              responseRegenerationOperation == nil,
              let leaf = visibleMessages.last,
              !leaf.id.rawValue.hasPrefix("local-"),
              leaf.parentMessageID != nil,
              !Self.isCompactedLeaf(leaf) else { return nil }
        return leaf
    }

    /// A message whose content is only a saved summary: compacting again
    /// would summarize nothing new.
    static func isCompactedLeaf(_ message: ChatMessage) -> Bool {
        !message.content.isEmpty && message.content.allSatisfy {
            if case .summary = $0 { true } else { false }
        }
    }

    /// The running response's start time, which a queued compaction must name.
    var compactableGenerationCreatedAt: Int64? {
        guard isStreaming, let handle = activeGeneration, handle.conversationID == conversation.id else { return nil }
        return handle.generationCreatedAt
    }

    /// Manual compaction of an idle chat: a summarize-only turn under the
    /// branch's leaf. The summary streams in like a reply and every later
    /// turn starts from it.
    func compactConversation() async {
        guard let leaf = compactionLeaf else { return }
        let clientRequestID = UUID()
        let expectedPredecessorCreatedAt: Int64? = if let snapshot = generationSnapshot,
                                                      snapshot.handle.conversationID == conversation.id,
                                                      snapshot.state.isTerminal {
            snapshot.handle.generationCreatedAt
        } else {
            nil
        }
        do {
            let outcome = try await repository.send(ChatRequest(
                profileID: profileID,
                accountID: accountID,
                conversation: conversation,
                parentMessageID: leaf.id,
                text: "",
                expectedPredecessorCreatedAt: expectedPredecessorCreatedAt,
                clientRequestID: clientRequestID,
                clientMessageID: leaf.id,
                action: .compact(leafMessageID: leaf.id)
            ))
            try Task.checkCancellation()
            switch outcome {
            case let .streaming(handle):
                guard owns(handle), handle.clientRequestID == clientRequestID else {
                    await reload()
                    return
                }
                acceptStreamingCompaction(handle: handle, leaf: leaf)
            case let .failed(_, failure):
                await reload()
                errorMessage = failure.message
            case .settled, .aborted, .handoff:
                await reload()
            }
        } catch is CancellationError {
            return
        } catch {
            if error.isUnauthorized {
                await onUnauthorized()
            } else {
                // The request may have reached the server: refresh rather than repeat it.
                historyState = .notCurrent
                errorMessage = error.userFacingMessage
            }
        }
    }

    private func acceptStreamingCompaction(handle: GenerationHandle, leaf: ChatMessage) {
        let localAssistantID = MessageID(rawValue: "local-assistant-\(UUID().uuidString)")
        let generationOperationID = UUID()
        messages.append(ChatMessage(
            id: localAssistantID,
            conversationID: conversation.id,
            parentMessageID: leaf.id,
            content: [.text("")],
            author: .assistant(name: conversation.model ?? "Assistant"),
            model: conversation.model,
            endpoint: conversation.target?.endpoint,
            createdAt: now()
        ))
        branchSelection[.message(leaf.id)] = localAssistantID
        preferredBranchFocusID = localAssistantID
        preferredBranchFallbackID = leaf.id
        optimisticUserID = nil
        optimisticAssistantID = localAssistantID
        activeGeneration = handle
        activeOperationID = generationOperationID
        generationSnapshot = GenerationSnapshot(handle: handle, state: .starting)
        isStreaming = true
        isStopping = false
        stopRequested = false
        historyState = .notCurrent
        errorMessage = nil
        reconcileBranchSelection()

        sendTask = Task { [weak self] in
            guard let self else { return }
            await self.consumeSnapshots(handle: handle, operationID: generationOperationID)
        }
    }
}
