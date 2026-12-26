import Foundation
import LibreChatDomain
import LibreChatProtocol

extension ChatModel {
    /// The message an idle compaction would summarize up to: the selected
    /// branch's confirmed leaf, unless it is itself a compaction summary.
    var compactionLeaf: ChatMessage? {
        // A paused or recovering response still owns the chat through its
        // handle, even while nothing streams.
        guard !isMutatingMessage, !isStreaming, state == .loaded, !conversation.id.isLocalDraft, isCodeWorkspaceReady,
              activeGeneration == nil, activeOperationID == nil,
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
        // Owned before the first suspension, as a send is, so nothing else
        // can start on this chat while admission is in flight.
        let operationID = UUID()
        activeOperationID = operationID
        isStreaming = true
        isStopping = false
        stopRequested = false
        errorMessage = nil
        historyState = .notCurrent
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
                action: .compact(leafMessageID: leaf.id),
                codeApprovalMode: submittedCodeApprovalMode,
                codeWorkspace: codeWorkspaceSubmission
            ))
            try Task.checkCancellation()
            guard activeOperationID == operationID else { return }
            switch outcome {
            case let .streaming(handle):
                guard owns(handle), handle.clientRequestID == clientRequestID else {
                    finishOperation(operationID)
                    await reload()
                    return
                }
                acceptStreamingCompaction(handle: handle, leaf: leaf, operationID: operationID)
            case let .handoff(handle):
                guard owns(handle) else {
                    finishOperation(operationID)
                    await reload()
                    return
                }
                await attachCompactionWinner(handle, operationID: operationID)
            case let .failed(_, failure):
                finishOperation(operationID)
                await reload()
                errorMessage = failure.message
            case .settled, .aborted:
                finishOperation(operationID)
                await reload()
            }
        } catch is CancellationError {
            finishOperation(operationID)
        } catch {
            finishOperation(operationID)
            if error.isUnauthorized {
                await onUnauthorized()
            } else {
                // The request may have reached the server: refresh rather than repeat it.
                historyState = .notCurrent
                errorMessage = error.userFacingMessage
            }
        }
    }

    private func acceptStreamingCompaction(handle: GenerationHandle, leaf: ChatMessage, operationID: UUID) {
        let localAssistantID = MessageID(rawValue: "local-assistant-\(UUID().uuidString)")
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
        generationSnapshot = GenerationSnapshot(handle: handle, state: .starting)
        historyState = .notCurrent
        errorMessage = nil
        reconcileBranchSelection()

        sendTask = Task { [weak self] in
            guard let self else { return }
            if self.stopRequested { self.requestStop(handle, operationID: operationID) }
            await self.consumeSnapshots(handle: handle, operationID: operationID)
        }
    }

    /// Another client's response won admission. Follow it, as a send that
    /// lost admission does, instead of leaving the chat looking idle.
    private func attachCompactionWinner(_ handle: GenerationHandle, operationID: UUID) async {
        activeGeneration = handle
        generationSnapshot = GenerationSnapshot(handle: handle, state: .reconciling)
        // A Stop tapped during admission was never sent to this winner, so the
        // composer must offer Stop again rather than stay on "Stopping".
        stopRequested = false
        isStopping = false
        do {
            let reconciled = try await repository.reconcile(handle)
            guard activeOperationID == operationID, activeGeneration == handle else { return }
            apply(reconciled)
            errorMessage = "Another reply is already running, so older messages were not summarized."
            guard !reconciled.state.isTerminal else {
                await reloadAfterGeneration()
                finishOperation(operationID)
                return
            }
            try await repository.resume(handle)
            guard activeOperationID == operationID, activeGeneration == handle else { return }
            await consumeSnapshots(handle: handle, operationID: operationID)
        } catch is CancellationError {
            // A profile switch or explicit teardown owns the subsequent UI.
        } catch {
            guard activeOperationID == operationID, activeGeneration == handle else { return }
            // Keep the proven winner's handle so Resume can reconnect, as a
            // send that lost admission does; only this operation ends.
            isStreaming = false
            isStopping = false
            stopRequested = false
            activeOperationID = nil
            historyState = .notCurrent
            errorMessage = error.isUnauthorized
                ? nil
                : "The connection to a newer reply was lost. Tap Resume to continue it."
            if error.isUnauthorized { await onUnauthorized() }
        }
    }
}
