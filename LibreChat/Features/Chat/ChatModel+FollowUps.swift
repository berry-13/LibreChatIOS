import DesignKit
import Foundation
import LibreChatDomain
import LibreChatProtocol
import OSLog

extension ChatModel {
    var activeFollowUpItems: [FollowUpQueueItem] {
        (followUpQueue?.items ?? []).filter { item in
            if case .delivered = item.state { return false }
            if case .deliveredWithoutEpoch = item.state { return false }
            return true
        }
    }

    var isFollowUpMutationInProgress: Bool { followUpOperation != nil }

    func canRetryQueuedFollowUp(_ item: FollowUpQueueItem) -> Bool {
        guard case .queued = item.state,
              followUpOperation == nil,
              canGenerateRemotely(),
              routingState == .authoritative,
              historyState == .authoritative,
              item.namespace.profileID == profileID,
              item.namespace.accountID == accountID,
              item.namespace.conversationID == conversation.id,
              let signal = generationSnapshot.flatMap(followUpSignal(from:)),
              case let .completed(handle, _) = signal,
              handle == item.sourceAnchor.handle,
              generationSnapshot?.response?.parentMessageID == item.sourceAnchor.sourceUserMessageID
        else { return false }
        return true
    }

    var canQueueFollowUp: Bool {
        guard canGenerateRemotely(),
              isStreaming,
              !keepsComparing,
              selectedSkillNames.isEmpty,
              pendingReasoning == nil,
              !conversation.isTemporaryConversation,
              followUpOperation == nil,
              !conversation.id.isLocalDraft,
              routingState == .authoritative,
              historyState != .unavailable,
              let target = conversation.target,
              (try? FollowUpTargetFingerprint(target: target)) != nil,
              followUpAttachmentCandidates != nil,
              activeFollowUpSource != nil else { return false }
        let normalized = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        return !normalized.isEmpty && normalized.utf16.count <= 16_000
    }

    var followUpQueueDisabledReason: String? {
        guard isStreaming else { return nil }
        guard !keepsComparing else {
            return "A waiting message goes to one model only. Send it after both answers are finished to keep comparing."
        }
        guard selectedSkillNames.isEmpty else {
            return "A message with Skills cannot wait in line. Send it after the reply is finished."
        }
        guard pendingReasoning == nil else {
            return "A message with its own thinking level cannot wait in line. Send it after the reply is finished."
        }
        guard !conversation.isTemporaryConversation else {
            return "Messages in a temporary chat cannot wait in line. Send this one after the reply is finished."
        }
        guard canGenerateRemotely() else {
            return compatibilityWarning() ?? "Queueing is unavailable while offline."
        }
        guard followUpAttachmentCandidates != nil else {
            return uploadStatusMessage
                ?? "Wait until all files are uploaded."
        }
        guard activeFollowUpSource != nil else {
            return "The reply is just starting. Try again in a moment."
        }
        let normalized = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.isEmpty else { return "Write the next message before queueing it." }
        guard normalized.utf16.count <= 16_000 else {
            return "Shorten this queued message to 16,000 characters or fewer."
        }
        return followUpOperation == nil ? nil : "One moment, the waiting messages are being updated."
    }

    /// What the up arrow does. A reply takes a moment to end, and it can end
    /// under the finger, so the choice is made at the tap: queue behind the
    /// reply, or send when it is over.
    func submitDraft() {
        guard isStreaming else { return send() }
        guard canSendWhenFree else { return queueDraftFollowUp() }
        pendingSend = PendingSend(
            text: draft.trimmingCharacters(in: .whitespacesAndNewlines),
            uploadIDs: Set(uploads.map(\.id))
        )
    }

    var canSubmitDuringReply: Bool { canQueueFollowUp || canSendWhenFree }

    /// The reply is over but still being saved, or Stop was pressed: nothing
    /// queued now would be sent after it.
    private var canSendWhenFree: Bool {
        isStreaming
            && activeGeneration != nil
            && (isStopping || hasEnded(activeGeneration))
            && canGenerateRemotely()
            && followUpOperation == nil
            && uploadStatusMessage == nil
            && skillSelectionDisabledReason == nil
            && !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func hasEnded(_ handle: GenerationHandle?) -> Bool {
        guard let handle, handle == activeGeneration else { return true }
        return generationSnapshot?.handle == handle && generationSnapshot?.state.isTerminal == true
    }

    /// Sends the remembered message once, or queues it when another reply
    /// started first. A draft changed since the tap stays in the composer.
    func sendPendingDraft() {
        guard let pending = pendingSend, followUpOperation == nil else { return }
        guard draft.trimmingCharacters(in: .whitespacesAndNewlines) == pending.text else {
            pendingSend = nil
            return
        }
        let attached = Set(uploads.map(\.id))
        guard pending.uploadIDs.isSubset(of: attached) else { return }
        guard pending.uploadIDs == attached, preparingAttachmentCount == 0 else {
            pendingSend = nil
            return
        }
        if canSend {
            send()
        } else if canQueueFollowUp, !isStopping {
            pendingSend = nil
            queueDraftFollowUp()
        }
    }

    /// The reply ended while `text` was on its way into a queue that no longer
    /// waits for anything, so it is sent instead.
    func sendInsteadOfQueueing(_ text: String, uploadIDs: [UUID]) {
        stopKeeping(text)
        if draft.isEmpty {
            draft = text
            draftChanged()
        }
        guard draft.trimmingCharacters(in: .whitespacesAndNewlines) == text else {
            restoreUnqueuedText(text)
            return
        }
        pendingSend = PendingSend(text: text, uploadIDs: Set(uploadIDs))
        sendPendingDraft()
    }

    func finishFollowUpOperation(_ operation: FollowUpOperationKey) {
        guard followUpOperation == operation else { return }
        followUpOperation = nil
        sendPendingDraft()
    }

    func hasReplyEnded(for source: FollowUpSourceContext) -> Bool { hasEnded(source.handle) }

    func queueDraftFollowUp() {
        guard canQueueFollowUp,
              let source = activeFollowUpSource,
              let target = conversation.target,
              let queuedAttachments = followUpAttachmentCandidates else {
            errorMessage = followUpQueueDisabledReason
            return
        }
        let normalizedText = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        // The web queues with the server whenever it advertises queued turns;
        // preserve order behind local items and respect the server's ten-file cap.
        if !serverQueueUnsupported, queuedAttachments.count <= 10, activeFollowUpItems.isEmpty,
           source.handle.generationCreatedAt != nil {
            queueDraftOnServer(text: normalizedText, source: source, attachments: queuedAttachments)
            return
        }
        enqueueLocalFollowUp(
            text: normalizedText,
            source: source,
            target: target,
            queuedAttachments: queuedAttachments,
            ownsDraft: true
        )
    }

    /// Persists a follow-up to the local queue. `ownsDraft` is false when the
    /// text no longer lives in the composer (a server enqueue fell back), so
    /// the composer is left alone and a failure hands the text back.
    func enqueueLocalFollowUp(
        text normalizedText: String,
        source: FollowUpSourceContext,
        target: ConversationTarget,
        queuedAttachments: [FollowUpQueuedAttachment],
        ownsDraft: Bool
    ) {
        let operation = FollowUpOperationKey(
            id: UUID(),
            profileID: profileID,
            accountID: accountID,
            conversationID: conversation.id,
            kind: .enqueueDraft(source: source.handle)
        )
        followUpOperation = operation
        Task { [weak self] in
            guard let self else { return }
            defer {
                finishFollowUpOperation(operation)
            }
            do {
                let current = try await repository.followUpQueue(
                    conversationID: operation.conversationID
                )
                try Task.checkCancellation()
                guard isCurrentFollowUpOperation(operation) else { return }
                guard !hasReplyEnded(for: source) else {
                    sendInsteadOfQueueing(normalizedText, uploadIDs: queuedAttachments.map(\.uploadID))
                    return
                }
                let nextOrder = try Self.nextFollowUpOrder(after: current)
                let namespace = try FollowUpQueueNamespace(
                    profileID: profileID,
                    accountID: accountID,
                    conversationID: conversation.id
                )
                let item = try FollowUpQueueItem(
                    id: FollowUpQueueItemID(),
                    namespace: namespace,
                    order: nextOrder,
                    text: normalizedText,
                    attachments: queuedAttachments,
                    target: FollowUpTargetFingerprint(target: target),
                    sourceAnchor: FollowUpSourceAnchor(
                        handle: source.handle,
                        sourceUserMessageID: source.userMessageID
                    )
                )
                let updated = try await repository.enqueueFollowUp(item)
                try Task.checkCancellation()
                guard isCurrentFollowUpOperation(operation) else { return }
                // Nothing queued is sent on its own after Stop or a failure.
                // This one was tapped at that very moment, so it still is.
                if hasReplyEnded(for: source),
                   generationSnapshot?.handle == source.handle,
                   generationSnapshot?.state != .completed,
                   let withoutItem = try? await repository.removeQueuedFollowUp(
                       itemID: item.id,
                       conversationID: operation.conversationID
                   ) {
                    guard isCurrentFollowUpOperation(operation) else { return }
                    followUpQueue = withoutItem
                    sendInsteadOfQueueing(normalizedText, uploadIDs: queuedAttachments.map(\.uploadID))
                    return
                }
                followUpQueue = updated
                // The journal keeps it now, so the saved draft lets go of it.
                // Not before: the item above can still be taken out and sent.
                stopKeeping(normalizedText)
                if ownsDraft {
                    // Anything typed since the tap is the next message.
                    if draft.trimmingCharacters(in: .whitespacesAndNewlines) == normalizedText {
                        draftTask?.cancel()
                        draftTask = nil
                        draft = ""
                    }
                    await saveShownDraft()
                } else {
                    await saveDraftAfterQueueing()
                }
                if !queuedAttachments.isEmpty {
                    do {
                        try await uploadManager?.markQueued(
                            ids: queuedAttachments.map(\.uploadID),
                            conversationID: conversation.id
                        )
                    } catch {
                        // The queue journal is authoritative and the upload's
                        // completed state still renews its server hold. Never
                        // report the already-persisted item as not queued.
                        AppLog.uploads.error(
                            "Queued attachment ownership will be reconciled from the durable journal."
                        )
                    }
                    removeQueueOwnedUploadsFromComposer()
                }
                errorMessage = nil

                if let terminal = generationSnapshot.flatMap({ followUpSignal(from: $0) }),
                   terminal.handle == source.handle {
                    await continueWithFollowUpQueue(
                        after: terminal,
                        operationID: activeOperationID
                    )
                }
            } catch is CancellationError {
                return
            } catch {
                guard isCurrentFollowUpOperation(operation) else { return }
                if !ownsDraft { restoreUnqueuedText(normalizedText) }
                errorMessage = "This message was not queued. \(error.userFacingMessage)"
                if error.isUnauthorized { await onUnauthorized() }
            }
        }
    }

    func removeQueuedFollowUp(_ item: FollowUpQueueItem) {
        let canRemove: Bool
        switch item.state {
        case .queued, .blocked:
            canRemove = true
        case .reserved, .admitted, .deliveryUncertain, .committed,
             .deliveredWithoutEpoch, .delivered:
            canRemove = false
        }
        guard canRemove,
              followUpOperation == nil,
              item.namespace.profileID == profileID,
              item.namespace.accountID == accountID,
              item.namespace.conversationID == conversation.id else { return }
        let operation = FollowUpOperationKey(
            id: UUID(),
            profileID: profileID,
            accountID: accountID,
            conversationID: conversation.id,
            kind: .remove(item.id)
        )
        followUpOperation = operation
        Task { [weak self] in
            guard let self else { return }
            defer {
                if followUpOperation == operation { followUpOperation = nil }
            }
            do {
                let updated = try await repository.removeQueuedFollowUp(
                    itemID: item.id,
                    conversationID: operation.conversationID
                )
                guard isCurrentFollowUpOperation(operation) else { return }
                followUpQueue = updated
                let remainingUploadIDs = Set(updated.items.flatMap { $0.attachments.map(\.uploadID) })
                let releasedUploadIDs = item.attachments.map(\.uploadID).filter {
                    !remainingUploadIDs.contains($0)
                }
                if !releasedUploadIDs.isEmpty {
                    try await uploadManager?.markUnqueued(
                        ids: releasedUploadIDs,
                        conversationID: conversation.id
                    )
                }
                errorMessage = nil
            } catch is CancellationError {
                return
            } catch {
                guard isCurrentFollowUpOperation(operation) else { return }
                errorMessage = "The queued message could not be removed. \(error.userFacingMessage)"
                if error.isUnauthorized { await onUnauthorized() }
            }
        }
    }

    func retryQueuedFollowUp(_ item: FollowUpQueueItem) {
        guard canRetryQueuedFollowUp(item),
              let signal = generationSnapshot.flatMap(followUpSignal(from:)) else { return }
        let operation = FollowUpOperationKey(
            id: UUID(),
            profileID: profileID,
            accountID: accountID,
            conversationID: conversation.id,
            kind: .retry(item.id, source: signal.handle)
        )
        followUpOperation = operation
        Task { [weak self] in
            guard let self else { return }
            defer {
                if followUpOperation == operation { followUpOperation = nil }
            }
            _ = await continueWithFollowUpQueue(after: signal, operationID: nil)
        }
    }

    func refreshFollowUpState() async {
        guard !conversation.id.isLocalDraft,
              !conversation.isTemporaryConversation else {
            followUpQueue = nil
            recoverableSteerBatches = []
            return
        }
        await readServerQueuedTurns()
        do {
            let queue = try await repository.followUpQueue(conversationID: conversation.id)
            let recoveries = try await repository.recoverableSteerBatches(
                conversationID: conversation.id
            )
            guard queue.namespace.profileID == profileID,
                  queue.namespace.accountID == accountID,
                  queue.namespace.conversationID == conversation.id else { return }
            followUpQueue = queue
            await reconcileQueuedUploadOwnership(queue)
            recoverableSteerBatches = recoveries
                .filter { owns($0.handle) && !$0.steers.isEmpty }
                .sorted { $0.checkpointedAt > $1.checkpointedAt }
        } catch {
            // A corrupt journal or unavailable cache is never represented as
            // an empty queue. Keep the last truthful presentation snapshot.
            AppLog.persistence.error("Chat follow-up ownership refresh failed closed.")
            if error.isUnauthorized { await onUnauthorized() }
        }
    }

    static func nextFollowUpOrder(
        after snapshot: FollowUpQueueSnapshot
    ) throws -> FollowUpQueueOrder {
        guard let maximum = snapshot.items.map(\.order.rawValue).max() else {
            return FollowUpQueueOrder(rawValue: 1)
        }
        guard maximum < UInt64.max else { throw FollowUpQueueError.invalidReorder }
        return FollowUpQueueOrder(rawValue: maximum + 1)
    }

    func isCurrentFollowUpOperation(_ operation: FollowUpOperationKey) -> Bool {
        followUpOperation == operation
            && profileID == operation.profileID
            && accountID == operation.accountID
            && conversation.id == operation.conversationID
    }

    func followUpSignal(
        from snapshot: GenerationSnapshot
    ) -> FollowUpGenerationSignal? {
        guard owns(snapshot.handle), snapshot.state.isTerminal else { return nil }
        return switch snapshot.state {
        case .completed:
            if let responseID = snapshot.response?.id,
               !Self.isUnsavedMessageID(responseID) {
                .completed(handle: snapshot.handle, responseMessageID: responseID)
            } else {
                nil
            }
        case .aborted:
            .aborted(handle: snapshot.handle)
        case .failed:
            .failed(handle: snapshot.handle)
        case .superseded:
            .superseded(handle: snapshot.handle)
        default:
            nil
        }
    }

    func recoverableCompletionSignal(
        for handle: GenerationHandle
    ) -> FollowUpGenerationSignal? {
        guard let snapshot = generationSnapshot,
              snapshot.handle == handle,
              case .completed = snapshot.state,
              let responseID = snapshot.response?.id,
              let sourceUserID = snapshot.response?.parentMessageID,
              !Self.isUnsavedMessageID(responseID),
              !Self.isUnsavedMessageID(sourceUserID) else { return nil }
        return .completed(handle: handle, responseMessageID: responseID)
    }

    /// Drives a persisted queue transition and, when one item is admitted,
    /// hands its exact handle to a fresh snapshot consumer without blocking
    /// the queue mutation UI for the duration of the generation.
    @discardableResult
    func continueWithFollowUpQueue(
        after signal: FollowUpGenerationSignal,
        operationID: UUID?
    ) async -> Bool {
        do {
            let result = try await repository.drainFollowUp(after: signal)
            await refreshFollowUpState()
            switch result {
            case let .admitted(itemID, handle):
                guard owns(handle) else { return false }
                if let operationID, activeOperationID != operationID { return false }
                let nextOperationID = operationID ?? UUID()
                activeOperationID = nextOperationID
                activeGeneration = handle
                generationSnapshot = GenerationSnapshot(handle: handle, state: .starting)
                isStreaming = true
                isStopping = false
                stopRequested = false
                errorMessage = nil
                installAdmittedFollowUpUser(itemID: itemID, handle: handle)
                sendTask = Task { [weak self] in
                    guard let self else { return }
                    await consumeSnapshots(handle: handle, operationID: nextOperationID)
                }
                return true

            case .noWork, .committed, .deliveredWithoutEpoch, .delivered:
                return false
            case .deliveryUncertain:
                errorMessage = "Checking the queued message…"
            case .blocked:
                errorMessage = "The next queued message needs review before it can be sent."
            case .ambiguous:
                errorMessage = "It is not clear whether this waiting message was sent. Look in the chat before sending it again."
            }
        } catch FollowUpDrainError.unauthorized {
            await onUnauthorized()
        } catch is CancellationError {
            return false
        } catch {
            // Admission failures stay on the queue strip; the item keeps its
            // "Next message" state and drains again after the next response.
            // After a failed reply the message is why it failed, so it stays.
            if case .failed = signal { return false }
            errorMessage = nil
        }
        return false
    }

    private func installAdmittedFollowUpUser(
        itemID: FollowUpQueueItemID,
        handle: GenerationHandle
    ) {
        guard let item = followUpQueue?.items.first(where: { $0.id == itemID }),
              case let .admitted(attempt, admittedHandle) = item.state,
              admittedHandle == handle,
              !messages.contains(where: { $0.id == attempt.clientMessageID }) else { return }
        messages.append(ChatMessage(
            id: attempt.clientMessageID,
            conversationID: conversation.id,
            parentMessageID: attempt.fingerprint.parentMessageID,
            content: [.text(attempt.fingerprint.text)]
                + attempt.fingerprint.attachments.map { .file($0.file) },
            author: .user,
            model: conversation.model,
            endpoint: conversation.target?.endpoint,
            createdAt: Date()
        ))
        preferredBranchFocusID = attempt.clientMessageID
        preferredBranchFallbackID = attempt.fingerprint.parentMessageID
        reconcileBranchSelection()
    }
}

struct PendingSend: Equatable {
    let text: String
    let uploadIDs: Set<UUID>
}
