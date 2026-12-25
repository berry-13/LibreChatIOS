import DesignKit
import Foundation
import LibreChatDomain
import LibreChatProtocol

extension ChatModel {
    func consumeSnapshots(
        handle: GenerationHandle,
        operationID: UUID,
        preservingBranchSelection: [MessageTree.BranchParent: MessageID]? = nil,
        cancellationPolicy: SnapshotCancellationPolicy = .lifecycleOwnsRecovery
    ) async {
        let stream = await repository.snapshots(for: handle)
        do {
            for try await snapshot in stream {
                try Task.checkCancellation()
                guard activeGeneration == handle, activeOperationID == operationID else { return }
                apply(snapshot)
                if let preservingBranchSelection {
                    restoreBranchSelection(preservingBranchSelection)
                }
            }
            guard activeGeneration == handle, activeOperationID == operationID else { return }
            if generationSnapshot?.state.isTerminal == true {
                let followUpSignal = generationSnapshot.flatMap { self.followUpSignal(from: $0) }
                if preservingBranchSelection != nil {
                    preferredBranchFocusID = nil
                    preferredBranchFallbackID = nil
                }
                await reloadAfterGeneration()
                guard activeGeneration == handle, activeOperationID == operationID else { return }
                if let preservingBranchSelection {
                    restoreBranchSelection(preservingBranchSelection)
                }
                // Nothing queued is sent after a failure, so the message box is
                // free as soon as the reason shows, not after the queue refresh.
                if case let .failed(failure)? = generationSnapshot?.state {
                    errorMessage = failure.message
                    finishOperation(operationID)
                    if let followUpSignal {
                        _ = await continueWithFollowUpQueue(after: followUpSignal, operationID: nil)
                    }
                    return
                }
                if let followUpSignal,
                   await continueWithFollowUpQueue(
                       after: followUpSignal,
                       operationID: operationID
                   ) {
                    return
                }
                finishOperation(operationID)
            } else {
                isStreaming = false
                isStopping = false
                errorMessage = "The live connection paused. Your generation is saved and can be resumed."
            }
        } catch is CancellationError {
            switch cancellationPolicy {
            case .lifecycleOwnsRecovery:
                // Stop or background detachment owns subsequent recovery.
                break
            case .acknowledgedInteraction:
                await handleAcknowledgedInteractionAttachFailure(
                    CancellationError(),
                    handle: handle,
                    operationID: operationID
                )
            }
        } catch {
            guard activeGeneration == handle, activeOperationID == operationID else { return }
            isStreaming = false
            errorMessage = "The stream disconnected. Your generation is saved and can be resumed."
            if error.isUnauthorized { await onUnauthorized() }
        }
    }

    func requestStop(_ generation: GenerationHandle, operationID: UUID) {
        guard stopTask == nil else { return }
        stopTask = Task { [weak self] in
            guard let self else { return }
            do {
                try await repository.stop(generation)
            } catch is CancellationError {
                return
            } catch {
                guard activeOperationID == operationID else { return }
                isStopping = false
                stopRequested = false
                errorMessage = error.userFacingMessage
                if error.isUnauthorized { await onUnauthorized() }
            }
            stopTask = nil
        }
    }

    func apply(_ snapshot: GenerationSnapshot) {
        generationSnapshot = snapshot
        if let uncertainSteering,
           uncertainSteering.handle == snapshot.handle {
            let identityValues = Set(
                [uncertainSteering.clientSteerID, uncertainSteering.steerID].compactMap { $0 }
            )
            let isAuthoritativelyVisible = snapshot.pendingSteers.contains { steer in
                !identityValues.isDisjoint(with: Set([steer.id, steer.clientSteerID].compactMap { $0 }))
            } || snapshot.appliedSteers.contains { steer in
                !identityValues.isDisjoint(with: Set([steer.id, steer.clientSteerID].compactMap { $0 }))
            } || snapshot.recoverableSteers.contains { steer in
                !identityValues.isDisjoint(with: Set([steer.id, steer.clientSteerID].compactMap { $0 }))
            }
            if isAuthoritativelyVisible || snapshot.state.isTerminal {
                self.uncertainSteering = nil
            }
        }
        if let title = snapshot.title?.trimmingCharacters(in: .whitespacesAndNewlines),
           !title.isEmpty,
           title != conversation.title {
            let currentID = conversation.id
            conversation.title = title
            onConversationIdentityChanged(currentID, conversation)
        }
        if let respondingInteractionKey,
           snapshot.pendingInteraction.map({
               InteractionSubmissionKey(handle: snapshot.handle, interaction: $0)
           }) != respondingInteractionKey {
            isRespondingToInteraction = false
            self.respondingInteractionKey = nil
        }
        guard let response = snapshot.response else { return }
        // The text delta stream may omit agent attribution. Wait for
        // attributed content instead of presenting interleaved fragments.
        if admittedComparison?.handle == snapshot.handle,
           response.responseAgents.isEmpty, !snapshot.state.isTerminal { return }
        preferredBranchFocusID = response.id
        preferredBranchFallbackID = response.parentMessageID
        let shown = messages.first { $0.id == optimisticAssistantID } ?? messages.first { $0.id == response.id }
        thinkingTimes.update(
            from: shown?.content ?? response.content,
            to: response.content,
            isFinal: snapshot.state.isTerminal
        )
        if let optimisticAssistantID,
           messages.contains(where: { $0.id == optimisticAssistantID }) {
            updateMessage(id: optimisticAssistantID) { message in
                message.content = response.content
                message.responseAgents = response.responseAgents
            }
        } else if let responseIndex = messages.firstIndex(where: { $0.id == response.id }) {
            messages[responseIndex] = response
            optimisticAssistantID = response.id
        } else {
            messages.append(response)
            optimisticAssistantID = response.id
        }
        reconcileBranchSelection()
        sendPendingDraft()
    }

    /// Rebuilds the message graph and its render-facing branch exactly when
    /// history or branch selection changes. The projection retains stable
    /// message and branch-entry values for unchanged rows, allowing SwiftUI's
    /// `ForEach` to diff by the server message ID rather than rebuilding tree
    /// structure from each body evaluation.
    /// Streaming-only: swap the final visible entry's message without
    /// touching the tree. Structural truth is refreshed by the full rebuild
    /// that runs when the generation terminalizes.
    func applyStreamingTextUpdate(_ newLast: ChatMessage) {
        var entries = renderProjection.visibleEntries
        guard let lastIndex = entries.indices.last,
              entries[lastIndex].message.id == newLast.id else {
            rebuildChatRenderProjection()
            return
        }
        entries[lastIndex] = MessageTree.BranchEntry(
            parent: entries[lastIndex].parent,
            message: newLast,
            siblings: entries[lastIndex].siblings,
            selectedIndex: entries[lastIndex].selectedIndex
        )
        let visibleMessages = entries.map(\.message)
        renderProjection = ChatRenderProjection(
            revision: renderProjection.revision &+ 1,
            isStructurallyValid: renderProjection.isStructurallyValid,
            visibleEntries: entries,
            visibleMessages: visibleMessages,
            visibleMessageCount: visibleMessages.count,
            lastVisibleMessageID: newLast.id,
            lastVisiblePlainTextRevision: renderProjection.lastVisiblePlainTextRevision &+ 1,
            lastVisiblePlainText: newLast.plainText
        )
    }
}
