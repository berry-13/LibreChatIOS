import Foundation
import LibreChatDomain
import LibreChatProtocol

/// A follow-up the server queues for this chat (`useQueueEnqueue`'s
/// server-owned row), keyed by the request ID this client chose.
struct ServerQueuedTurn: Identifiable, Equatable {
    enum State: Equatable {
        /// The enqueue POST is in flight.
        case sending
        /// The server holds the turn.
        case held(QueuedTurnReceipt)
        /// The POST's outcome is unknown; the list read settles it.
        case uncertain
        /// The server refused it and committed nothing.
        case rejected(message: String)
    }

    let id: String
    let text: String
    var state: State
    var pendingFileCount = 0
    var fileCount: Int { receipt?.fileIDs?.count ?? pendingFileCount }

    var receipt: QueuedTurnReceipt? {
        if case let .held(receipt) = state { return receipt }
        return nil
    }
}

extension ChatModel {
    /// Server queue rows still owed an outcome, which keep the list read polling.
    private var serverQueueNeedsPolling: Bool {
        serverQueuedTurns.contains { turn in
            switch turn.state {
            case .sending, .uncertain: true
            case let .held(receipt): receipt.isSettling || receipt.status == .admitted
            case .rejected: false
            }
        }
    }

    /// Queues the draft with the server, as the web does whenever the run's
    /// lineage is known. A server without queued turns gets the follow-up
    /// back in the local queue.
    func queueDraftOnServer(text: String, source: FollowUpSourceContext, attachments: [FollowUpQueuedAttachment]) {
        guard let createdAt = source.handle.generationCreatedAt else { return }
        let requestID = UUID().uuidString.lowercased()
        // Holding the queue action serializes enqueues, so a fallback to
        // the local queue never races another follow-up's.
        let operation = FollowUpOperationKey(
            id: UUID(),
            profileID: profileID,
            accountID: accountID,
            conversationID: conversation.id,
            kind: .enqueueDraft(source: source.handle)
        )
        followUpOperation = operation
        serverQueuedTurns.append(ServerQueuedTurn(
            id: requestID, text: text, state: .sending, pendingFileCount: attachments.count
        ))
        let uploadIDs = attachments.map(\.uploadID)
        uploads.removeAll { uploadIDs.contains($0.id) }
        draftTask?.cancel()
        draftTask = nil
        textsOnTheirWay.append(text)
        draft = ""
        let conversationID = conversation.id
        let request = QueuedTurnRequest(
            conversationID: conversationID.rawValue,
            parentMessageID: source.userMessageID.rawValue,
            clientRequestID: requestID,
            text: text,
            files: attachments.map { QueuedTurnFileReference(fileID: $0.file.id) },
            expectedPredecessorCreatedAt: createdAt
        )
        Task { [weak self] in
            guard let self else { return }
            defer { finishFollowUpOperation(operation) }
            // Before the request leaves, and without the usual wait.
            await saveShownDraft()
            if !uploadIDs.isEmpty {
                do {
                    guard let uploadManager else { throw LibreChatProtocolError.invalidResponse }
                    try await uploadManager.markQueued(
                        ids: uploadIDs, conversationID: conversationID, requestID: requestID
                    )
                } catch {
                    await settleFiles(requestID, in: conversationID)
                    serverQueuedTurns.removeAll { $0.id == requestID }
                    restoreUnqueuedText(text, reason: "Check the attachments before trying again.")
                    return
                }
            }
            do {
                let receipt = try await repository.enqueueQueuedTurn(request)
                guard receipt.clientRequestID == requestID, receipt.conversationID == conversationID.rawValue
                else { throw QueuedTurnFailure.uncertain }
                guard conversation.id == conversationID else { return }
                await applyQueuedTurnReceipts([receipt])
            } catch QueuedTurnFailure.unsupported {
                await settleFiles(requestID, in: conversationID)
                guard conversation.id == conversationID else { return }
                serverQueueUnsupported = true
                serverQueuedTurns.removeAll { $0.id == requestID }
                if followUpOperation == operation { followUpOperation = nil }
                // The captured text goes to the local queue directly: the
                // composer may already hold the next draft.
                guard let target = conversation.target else {
                    restoreUnqueuedText(text)
                    return
                }
                enqueueLocalFollowUp(
                    text: text,
                    source: source,
                    target: target,
                    queuedAttachments: attachments,
                    ownsDraft: false
                )
                return
            } catch let QueuedTurnFailure.rejected(_, message) {
                await settleFiles(requestID, in: conversationID)
                // Nothing was committed: the text is sent when the reply is
                // already over, and otherwise goes back to the composer.
                serverQueuedTurns.removeAll { $0.id == requestID }
                if conversation.id == conversationID, hasReplyEnded(for: source) {
                    sendInsteadOfQueueing(text, uploadIDs: uploadIDs)
                } else {
                    restoreUnqueuedText(text, reason: message)
                }
            } catch {
                if error.isUnauthorized { await onUnauthorized() }
                updateServerQueuedTurn(requestID) { $0.state = .uncertain }
            }
            startServerQueuePolling()
        }
    }

    /// Reads the turns the server holds for this chat, including ones queued
    /// from another device, and follows them until they settle.
    func refreshServerQueuedTurns() async {
        serverQueueSuspended = false
        await readServerQueuedTurns()
    }

    /// Without following them when nobody looks, such as below the lock.
    func readServerQueuedTurns() async {
        guard !serverQueueUnsupported, !conversation.id.isLocalDraft,
              !conversation.isTemporaryConversation else { return }
        let conversationID = conversation.id
        let owners = await uploadManager?.serverQueueOwners(in: conversationID) ?? []
        let restored = owners.subtracting(serverQueuedTurns.map(\.id))
        do {
            let receipts = try await repository.queuedTurns(
                conversationID: conversationID,
                knownRequestIDs: Array(restored) + serverQueuedTurns.map(\.id)
            )
            guard conversation.id == conversationID else { return }
            for id in restored.subtracting(receipts.map(\.clientRequestID)) {
                await settleFiles(id, in: conversationID)
            }
            await applyQueuedTurnReceipts(receipts, restored: restored)
            startServerQueuePolling()
        } catch QueuedTurnFailure.unsupported {
            for id in restored { await settleFiles(id, in: conversationID) }
            serverQueueUnsupported = true
        } catch {
            if error.isUnauthorized { await onUnauthorized() }
        }
    }

    /// Cancels a held turn, or forgets one the server refused.
    func cancelServerQueuedTurn(_ turn: ServerQueuedTurn) {
        guard let receipt = turn.receipt else {
            if case .rejected = turn.state { serverQueuedTurns.removeAll { $0.id == turn.id } }
            return
        }
        Task { [weak self] in
            guard let self else { return }
            do {
                let updated = try await repository.cancelQueuedTurn(id: receipt.queuedTurnID)
                await applyQueuedTurnReceipts([updated])
                if updated.status == .claimed || updated.status == .admitted {
                    errorMessage = "This message was already sent and can no longer be cancelled."
                }
            } catch {
                if error.isUnauthorized { await onUnauthorized() }
                errorMessage = "This queued message could not be cancelled. \(error.userFacingMessage)"
            }
        }
    }

    private func settleFiles(_ id: String, in chat: ConversationID, admitted: Bool = false) async {
        do {
            try await uploadManager?.settleServerUploads(requestID: id, conversationID: chat, admitted: admitted)
        } catch {
            errorMessage = "Couldn’t update the queued attachments. Refresh the chat to try again."
        }
    }

    /// Folds the server's receipts into the rows this client holds.
    func applyQueuedTurnReceipts(_ receipts: [QueuedTurnReceipt], restored: Set<String> = []) async {
        let keptBefore = textsOnTheirWay.count
        for receipt in receipts where receipt.conversationID == conversation.id.rawValue {
            if [.admitted, .dead, .cancelled].contains(receipt.status) {
                let chat = conversation.id
                await settleFiles(receipt.clientRequestID, in: chat, admitted: receipt.status == .admitted)
                guard conversation.id == chat else { return }
            }
            if let index = serverQueuedTurns.firstIndex(where: { $0.id == receipt.clientRequestID }) {
                if serverQueuedTurns[index].receipt == nil { stopKeeping(serverQueuedTurns[index].text) }
                serverQueuedTurns[index].state = .held(receipt)
            } else if receipt.isSettling || restored.contains(receipt.clientRequestID) {
                // A failed turn restored from upload ownership needs its text
                // back too. Never import another device’s historical failures.
                serverQueuedTurns.append(ServerQueuedTurn(id: receipt.clientRequestID, text: receipt.text, state: .held(receipt)))
            }
        }
        for dead in serverQueuedTurns where dead.receipt?.status == .dead {
            if draft != dead.text { restoreUnqueuedText(dead.text, reason: dead.receipt?.failureMessage) }
        }
        serverQueuedTurns.removeAll { $0.receipt?.status == .cancelled || $0.receipt?.status == .dead }
        if textsOnTheirWay.count != keptBefore { await saveDraftAfterQueueing() }
    }

    /// Polls the list read every two seconds while a row is unsettled, and
    /// attaches to the run the server starts for an admitted turn.
    func startServerQueuePolling() {
        guard serverQueueTask == nil, !serverQueueSuspended, serverQueueNeedsPolling else { return }
        let conversationID = conversation.id
        serverQueueTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self, !serverQueueSuspended, conversation.id == conversationID,
                      serverQueueNeedsPolling else { break }
                // Only rows settled before the read began can be judged by it.
                let asked = Set(serverQueuedTurns.filter { $0.state != .sending }.map(\.id))
                do {
                    let receipts = try await repository.queuedTurns(
                        conversationID: conversationID,
                        knownRequestIDs: serverQueuedTurns.map(\.id)
                    )
                    guard conversation.id == conversationID else { break }
                    // A row the server does not know after a settled read was never committed.
                    let known = Set(receipts.map(\.clientRequestID))
                    // An acknowledged turn can vanish too, when a process-local
                    // queue restarts: either way it will never be sent.
                    for turn in serverQueuedTurns where asked.contains(turn.id) && !known.contains(turn.id) {
                        serverQueuedTurns.removeAll { $0.id == turn.id }
                        await settleFiles(turn.id, in: conversationID)
                        restoreUnqueuedText(turn.text)
                    }
                    await applyQueuedTurnReceipts(receipts)
                    await attachAdmittedQueuedTurn()
                } catch {
                    if error.isUnauthorized {
                        await onUnauthorized()
                        break
                    }
                }
                try? await Task.sleep(for: .seconds(2))
            }
            // A cancelled loop was already replaced or suspended.
            if !Task.isCancelled { self?.serverQueueTask = nil }
        }
    }

    /// Stops polling and attaching while the chat is off screen or the app
    /// is inactive, as stream teardown does; activation reconciles again.
    func suspendServerQueue() {
        serverQueueSuspended = true
        serverQueueTask?.cancel()
        serverQueueTask = nil
    }

    /// Follows the run the server started for the oldest admitted turn once
    /// this chat is idle, as the web attaches to an owed successor.
    private func attachAdmittedQueuedTurn() async {
        // Idle means no reply is streaming: recovery can leave a finished
        // operation installed, which must not block the successor.
        guard !isStreaming, !isMutatingMessage, !serverQueueSuspended,
              let turn = serverQueuedTurns.first(where: { $0.receipt?.status == .admitted }),
              let createdAt = turn.receipt?.generationCreatedAt else { return }
        let conversationID = conversation.id
        let snapshot: GenerationSnapshot?
        do {
            snapshot = try await repository.queuedTurnGeneration(conversationID: conversationID, generationCreatedAt: createdAt)
        } catch {
            return
        }
        guard conversation.id == conversationID, !isStreaming, !isMutatingMessage, !serverQueueSuspended else { return }
        serverQueuedTurns.removeAll { $0.id == turn.id }
        guard let snapshot, owns(snapshot.handle) else {
            // The run already ended: its turn is in history.
            await reload()
            return
        }
        let handle = snapshot.handle
        let operationID = UUID()
        activeOperationID = operationID
        activeGeneration = handle
        // The successor owns the streamed reply, never a recovered predecessor's.
        optimisticAssistantID = snapshot.response?.id
        preferredBranchFocusID = snapshot.response?.id
        preferredBranchFallbackID = snapshot.response?.parentMessageID
        isStreaming = true
        isStopping = false
        // The reply is followed outside the polling task, which suspending
        // the queue cancels; the stream keeps its own operation ownership.
        Task { [weak self] in
            await self?.followQueuedSuccessor(snapshot, operationID: operationID)
        }
    }

    private func followQueuedSuccessor(_ snapshot: GenerationSnapshot, operationID: UUID) async {
        let handle = snapshot.handle
        await reload()
        guard activeGeneration == handle, activeOperationID == operationID else { return }
        apply(snapshot)
        if snapshot.state.isTerminal {
            await reloadAfterGeneration()
            finishOperation(operationID)
            return
        }
        do {
            try await repository.resume(handle)
            guard activeGeneration == handle, activeOperationID == operationID else { return }
            await consumeSnapshots(handle: handle, operationID: operationID)
        } catch {
            guard activeGeneration == handle, activeOperationID == operationID else { return }
            isStreaming = false
            errorMessage = "A queued message started, but its reply could not be followed. \(error.userFacingMessage)"
            if error.isUnauthorized { await onUnauthorized() }
        }
    }

    /// Hands a follow-up that never reached a queue back to the composer,
    /// after anything typed since, so no text is lost.
    func restoreUnqueuedText(_ text: String, reason: String? = nil) {
        stopKeeping(text)
        draft = draft.isEmpty ? text : draft + "\n\n" + text
        draftChanged()
        errorMessage = "This message was not sent. It is back in the composer."
            + (reason.map { " \($0)" } ?? "")
    }

    private func updateServerQueuedTurn(_ id: String, _ change: (inout ServerQueuedTurn) -> Void) {
        guard let index = serverQueuedTurns.firstIndex(where: { $0.id == id }) else { return }
        change(&serverQueuedTurns[index])
    }
}
