import DesignKit
import Foundation
import LibreChatDomain
import LibreChatProtocol
import OSLog

extension ChatModel {
    /// A reply that has not ended and that nothing is following.
    var canResume: Bool {
        activeGeneration != nil && !isStreaming && generationSnapshot?.state.isTerminal != true
    }

    func retryRecovery() {
        if let key = respondingInteractionKey,
           let interaction = generationSnapshot?.pendingInteraction,
           interaction == key.interaction,
           activeGeneration == key.handle,
           let operationID = activeOperationID,
           owns(key.handle) {
            interactionTask?.cancel()
            interactionTask = Task { [weak self] in
                guard let self else { return }
                await reconcileAmbiguousInteractionSubmission(
                    key: key,
                    submittedInteraction: interaction,
                    operationID: operationID
                )
            }
            return
        }
        guard let handle = activeGeneration,
              owns(handle),
              !isStreaming else { return }
        sendTask?.cancel()
        isStreaming = true
        errorMessage = nil
        let operationID = UUID()
        activeOperationID = operationID
        sendTask = Task { [weak self] in
            guard let self else { return }
            do {
                try await repository.resume(handle)
            } catch is CancellationError {
                return
            } catch {
                guard activeOperationID == operationID, activeGeneration == handle else { return }
                isStreaming = false
                errorMessage = error.userFacingMessage
                if error.isUnauthorized { await onUnauthorized() }
                return
            }
            await consumeSnapshots(handle: handle, operationID: operationID)
        }
    }

    /// Reattaches the visible chat after app-level foreground reconciliation.
    ///
    /// Every signal is consumed at most once. Existing generation ownership is
    /// exact-handle matched; a chat without an active handle may adopt only a
    /// reconciled snapshot in its own profile/account/conversation namespace.
    func applyForegroundGenerationRecovery(_ signal: GenerationRecoverySignal) async {
        guard signal.sequence != lastGenerationRecoverySequence,
              signal.profileID == profileID,
              signal.accountID == accountID else { return }

        // Consume before the first suspension so duplicate deliveries of the
        // same app-level signal cannot race through queue refresh or stream
        // attachment. Queue reconciliation runs before active-job discovery,
        // so the visible chat must refresh that journal even when no active
        // generation snapshot remains.
        lastGenerationRecoverySequence = signal.sequence
        let priorFollowUpQueue = followUpQueue
        await refreshFollowUpState()
        if followUpQueue != priorFollowUpQueue {
            await reload()
        }

        if signal.trigger == .connectivity {
            await applyConnectivityGenerationRecovery(signal)
            return
        }

        let ownedSnapshots = signal.activeSnapshots
            .filter { owns($0.handle) }
            .sorted { $0.updatedAt > $1.updatedAt }
        let previouslyActiveHandle = activeGeneration
        // A message on its way is the one to follow, unless the server refuses
        // it. Taking over would cancel its request and lose its text.
        guard previouslyActiveHandle != nil || !isStreaming else {
            recoveryPostponed = !ownedSnapshots.isEmpty
            return
        }
        let recoveredSnapshot: GenerationSnapshot?
        if let previouslyActiveHandle {
            recoveredSnapshot = ownedSnapshots.first { $0.handle == previouslyActiveHandle }
        } else {
            recoveredSnapshot = ownedSnapshots.first
        }
        guard let handle = recoveredSnapshot?.handle ?? previouslyActiveHandle,
              owns(handle) else {
            return
        }

        sendTask?.cancel()
        sendTask = nil
        let operationID = UUID()
        activeOperationID = operationID
        activeGeneration = handle
        isStreaming = true
        isStopping = false
        errorMessage = nil
        await Task.yield()

        do {
            try Task.checkCancellation()
            let snapshot = if let recoveredSnapshot {
                recoveredSnapshot
            } else {
                try await repository.reconcile(handle)
            }
            try Task.checkCancellation()
            guard owns(handle),
                  activeGeneration == handle,
                  activeOperationID == operationID,
                  lastGenerationRecoverySequence == signal.sequence else { return }

            apply(snapshot)
            if snapshot.state.isTerminal {
                let followUpSignal = self.followUpSignal(from: snapshot)
                await reloadAfterGeneration()
                guard activeGeneration == handle, activeOperationID == operationID else { return }
                if let followUpSignal,
                   await continueWithFollowUpQueue(
                       after: followUpSignal,
                       operationID: operationID
                   ) {
                    return
                }
                finishOperation(operationID)
                return
            }

            AppLog.generation.info(
                "Visible chat accepted foreground generation recovery; activeMatch=\(recoveredSnapshot != nil, privacy: .public)."
            )
            try await repository.resume(handle)
            try Task.checkCancellation()
            guard activeGeneration == handle, activeOperationID == operationID else { return }
            await consumeSnapshots(handle: handle, operationID: operationID)
        } catch is CancellationError {
            return
        } catch {
            guard activeGeneration == handle, activeOperationID == operationID else { return }
            isStreaming = false
            isStopping = false
            errorMessage = "A reply is not finished. Tap Resume to continue it. \(error.userFacingMessage)"
            if error.isUnauthorized { await onUnauthorized() }
        }
    }

    #if DEBUG
    /// Installs a server-proven replacement epoch for deterministic race tests.
    /// Production replacement/handoff paths retain their own reconciliation
    /// proof; this seam exists only so suspended mutation acknowledgements can
    /// be verified against a generation identity change without weakening the
    /// foreground exact-handle adoption policy.
    func installAuthoritativeGenerationForTesting(_ snapshot: GenerationSnapshot) {
        guard owns(snapshot.handle) else { return }
        activeOperationID = UUID()
        activeGeneration = snapshot.handle
        generationSnapshot = snapshot
        isStreaming = !snapshot.state.isTerminal
        isStopping = false
        stopRequested = false
        errorMessage = nil
    }
    #endif

    /// Reopens a paused, owned stream once for an offline-to-online signal.
    ///
    /// Connectivity recovery never adopts a newly discovered handle and never
    /// interrupts a live stream. Foreground recovery remains responsible for
    /// the broader reconciliation/adoption path.
    private func applyConnectivityGenerationRecovery(_ signal: GenerationRecoverySignal) async {
        lastGenerationRecoverySequence = signal.sequence
        guard canGenerateRemotely(),
              !isStreaming,
              let handle = activeGeneration,
              owns(handle),
              generationSnapshot?.state.isTerminal != true,
              let snapshot = signal.activeSnapshots.first(where: {
                  $0.handle == handle && owns($0.handle) && !$0.state.isTerminal
              }) else { return }

        // The sequence was consumed before suspension, so duplicate view
        // deliveries cannot produce a second retry for this connectivity edge.
        sendTask?.cancel()
        let operationID = UUID()
        activeOperationID = operationID
        isStreaming = true
        isStopping = false
        errorMessage = nil
        apply(snapshot)
        await Task.yield()

        do {
            try Task.checkCancellation()
            guard activeGeneration == handle,
                  activeOperationID == operationID,
                  generationSnapshot?.state.isTerminal != true else { return }
            try await repository.resume(handle)
            try Task.checkCancellation()
            guard activeGeneration == handle,
                  activeOperationID == operationID else { return }
            await consumeSnapshots(handle: handle, operationID: operationID)
        } catch is CancellationError {
            return
        } catch {
            guard activeGeneration == handle,
                  activeOperationID == operationID else { return }
            isStreaming = false
            isStopping = false
            errorMessage = "A reply is not finished. Tap Resume to continue it. \(error.userFacingMessage)"
            if error.isUnauthorized { await onUnauthorized() }
        }
    }

    func recoverGenerationIfNeeded() async {
        guard let snapshot = try? await repository.recoverableGenerations()
            .first(where: { owns($0.handle) }) else { return }
        // A message sent in the meantime is the one to follow, unless the
        // server refuses it.
        guard !isStreaming, activeGeneration == nil else {
            recoveryPostponed = activeGeneration == nil
            return
        }
        generationSnapshot = snapshot
        activeGeneration = snapshot.handle
        let operationID = UUID()
        activeOperationID = operationID
        optimisticAssistantID = snapshot.response?.id
        preferredBranchFocusID = snapshot.response?.id
        preferredBranchFallbackID = snapshot.response?.parentMessageID
        if let response = snapshot.response, !messages.contains(where: { $0.id == response.id }) {
            messages.append(response)
        }
        reconcileBranchSelection()
        do {
            let reconciled = try await repository.reconcile(snapshot.handle)
            // The next reply can have started while the server was asked.
            guard activeOperationID == operationID, activeGeneration == snapshot.handle else { return }
            apply(reconciled)
            guard reconciled.state.isTerminal else { return retryRecovery() }
            await reloadAfterGeneration()
            finishOperation(operationID)
        } catch {
            guard activeOperationID == operationID, activeGeneration == snapshot.handle else { return }
            errorMessage = "A reply is not finished. Tap Resume to continue it."
        }
    }

    func reloadAfterGeneration() async {
        await reload()
        if (routingState != .authoritative || historyState != .authoritative),
           errorMessage == nil {
            errorMessage = "The reply is finished, but the chat could not be updated."
        }
    }
}
