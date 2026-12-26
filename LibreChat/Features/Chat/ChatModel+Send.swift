import DesignKit
import Foundation
import LibreChatDomain
import LibreChatProtocol

extension ChatModel {
    func send() {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard canSend, !text.isEmpty else {
            errorMessage = generationDisabledReason
            return
        }
        pendingSend = nil
        startSend(text: text, fromComposer: true)
    }

    /// An MCP App's `ui/message`: a new turn carrying only the App's text.
    /// As on the web, the composer's draft, files, skill picks and thinking
    /// level stay where they are.
    @discardableResult
    func sendAppMessage(_ text: String) -> Bool {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard comparison == nil, canStartTurn, isCodeWorkspaceReady, !text.isEmpty else { return false }
        startSend(text: text, fromComposer: false)
        return true
    }

    private func startSend(text: String, fromComposer: Bool) {
        // App submissions never took the composer's state, so a failure
        // must not write an old snapshot of it back.
        let originalDraft: String? = fromComposer ? draft : nil
        let originalManualSkills: [String]? = fromComposer ? selectedSkillNames : nil
        let requestManualSkills = originalManualSkills ?? []
        let reasoning = fromComposer ? pendingReasoning.flatMap { pick in
            thinkingSettingTarget == thinkingTarget && thinkingSetting?.supports(pick) == true ? pick : nil
        } : nil
        let completedUploads = fromComposer ? uploads.filter { $0.state == .completed } : []
        let attachments = completedUploads.compactMap(\.remoteFile)
        guard completedUploads.count == attachments.count else {
            errorMessage = "One attachment is not ready to send."
            return
        }
        // `messages` is the complete flat server graph. Its final element can
        // belong to an unselected branch; only the projected branch tail is a
        // valid generation head. Nil is reserved for an authoritative empty
        // history (including a native local draft's first send).
        let parentID = selectedBranchTail?.id
        guard messages.isEmpty || parentID != nil else {
            errorMessage = "The last message is not saved. Open another chat, come back, then send."
            return
        }
        let localUserID = MessageID(rawValue: "local-user-\(UUID().uuidString)")
        let localAssistantID = MessageID(rawValue: "local-assistant-\(UUID().uuidString)")
        let operationID = UUID()
        let expectedPredecessorCreatedAt: Int64? = if let snapshot = generationSnapshot,
                                                      snapshot.handle.conversationID == conversation.id {
            switch snapshot.state {
            case .completed, .aborted, .failed: snapshot.handle.generationCreatedAt
            default: nil
            }
        } else {
            nil
        }

        branchSelectionBeforeOptimisticSend = branchSelection
        preferredBranchFocusID = nil
        preferredBranchFallbackID = nil
        messages.append(ChatMessage(
            id: localUserID,
            conversationID: conversation.id,
            parentMessageID: parentID,
            content: [.text(text)] + attachments.map(MessageContent.file),
            author: .user,
            model: conversation.model,
            endpoint: conversation.target?.endpoint,
            createdAt: Date(),
            manualSkills: requestManualSkills.isEmpty ? nil : requestManualSkills,
            reasoningOverride: reasoning
        ))
        messages.append(ChatMessage(
            id: localAssistantID,
            conversationID: conversation.id,
            parentMessageID: localUserID,
            content: [.text("")],
            author: .assistant(name: conversation.model ?? "Assistant"),
            model: conversation.model,
            endpoint: conversation.target?.endpoint,
            createdAt: Date()
        ))
        branchSelection[parentID.map(MessageTree.BranchParent.message) ?? .root] = localUserID
        branchSelection[.message(localUserID)] = localAssistantID

        optimisticUserID = localUserID
        optimisticAssistantID = localAssistantID
        if fromComposer {
            draft = ""
            selectedSkillNames = []
            pendingReasoning = nil
            draftChanged()
        }
        errorMessage = nil
        generationSnapshot = nil
        isStreaming = true
        historyState = .notCurrent
        isStopping = false
        stopRequested = false
        activeOperationID = operationID
        sendingUploadIDs = Set(completedUploads.map(\.id))

        sendTask = Task { [weak self] in
            guard let self else { return }
            let uploadIDs = completedUploads.map(\.id)
            await self.uploadManager?.beginSending(ids: uploadIDs, operation: operationID)
            await self.performSend(
                text: text,
                originalDraft: originalDraft,
                originalManualSkills: originalManualSkills,
                requestManualSkills: requestManualSkills,
                parentMessageID: parentID,
                attachments: attachments,
                uploadIDs: uploadIDs,
                expectedPredecessorCreatedAt: expectedPredecessorCreatedAt,
                reasoning: reasoning,
                operationID: operationID
            )
            await self.uploadManager?.endSending(operation: operationID)
        }
    }

    func stop() {
        guard isStreaming,
              !isStopping,
              steeringOperation == nil,
              let operationID = activeOperationID else { return }
        stopRequested = true
        isStopping = true
        if let generation = activeGeneration {
            requestStop(generation, operationID: operationID)
        }
    }

    private func performSend(
        text: String,
        originalDraft: String?,
        originalManualSkills: [String]?,
        requestManualSkills: [String],
        parentMessageID: MessageID?,
        attachments: [UploadedFile],
        uploadIDs: [UUID],
        expectedPredecessorCreatedAt: Int64?,
        reasoning: ReasoningOverride?,
        operationID: UUID
    ) async {
        let codeApprovalMode = submittedCodeApprovalMode
        let codeWorkspace = codeWorkspaceSubmission
        do {
            let outcome = try await repository.send(ChatRequest(
                profileID: profileID,
                accountID: accountID,
                conversation: conversation,
                parentMessageID: parentMessageID,
                text: text,
                attachments: attachments,
                manualSkills: requestManualSkills,
                expectedPredecessorCreatedAt: expectedPredecessorCreatedAt,
                reasoningOverride: reasoning,
                codeApprovalMode: codeApprovalMode,
                codeWorkspace: codeWorkspace,
                comparison: comparison?.target
            ))
            guard activeOperationID == operationID else { return }
            if case .settled = outcome, !keepsComparing { comparison = nil }
            switch outcome {
            case let .streaming(handle):
                let isOwnAccount = handle.profileID == profileID && handle.accountID == accountID
                // Checked before the files count as sent, or they would be gone.
                guard isOwnAccount,
                      handle.conversationID == conversation.id
                      || (conversation.id.isLocalDraft && !handle.conversationID.isLocalDraft) else {
                    rollbackOptimisticMessages(restoring: originalDraft)
                    if let originalManualSkills { selectedSkillNames = originalManualSkills }
                    errorMessage = isOwnAccount
                        ? "The server answered for another chat. Look at your chats before sending this again."
                        : "The reply belongs to another account. Look at your chats before sending this again."
                    finishOperation(operationID)
                    return
                }
                await uploadManager?.markAttached(ids: uploadIDs, conversationID: handle.conversationID)
                if handle.conversationID != conversation.id {
                    promoteLocalConversation(to: handle.conversationID)
                    let shouldContinue = await hydrateConversationRouting(
                        conversationID: handle.conversationID,
                        surfaceFailure: false
                    )
                    guard shouldContinue,
                          activeOperationID == operationID,
                          conversation.id == handle.conversationID else { return }
                }
                // The server sealed this decision with the admitted turn, so the
                // chat carries it from now on; a refused send leaves it undecided.
                recordSubmittedCodeDecision(codeWorkspace)
                activeGeneration = handle
                if let target = comparison?.target {
                    admittedComparison = (handle, target)
                    if !keepsComparing { comparison = nil }
                }
                if stopRequested {
                    requestStop(handle, operationID: operationID)
                }
                await consumeSnapshots(handle: handle, operationID: operationID)
            case let .handoff(handle):
                if let originalManualSkills { selectedSkillNames = originalManualSkills }
                await uploadManager?.endSending(operation: operationID)
                await adoptWinnerHandoff(
                    handle,
                    originalDraft: originalDraft,
                    operationID: operationID
                )
            case let .settled(conversationID):
                await finishTerminalStart(
                    conversationID: conversationID,
                    originalDraft: originalDraft,
                    originalManualSkills: originalManualSkills,
                    uploadIDs: uploadIDs,
                    operationID: operationID
                )
            case let .aborted(conversationID):
                await finishTerminalStart(
                    conversationID: conversationID,
                    originalDraft: originalDraft,
                    originalManualSkills: originalManualSkills,
                    uploadIDs: uploadIDs,
                    operationID: operationID
                )
            case let .failed(conversationID, failure):
                await finishTerminalStart(
                    conversationID: conversationID,
                    originalDraft: originalDraft,
                    originalManualSkills: originalManualSkills,
                    uploadIDs: uploadIDs,
                    operationID: operationID,
                    failure: failure
                )
            }
        } catch is CancellationError {
            if activeGeneration == nil {
                rollbackOptimisticMessages(restoring: originalDraft)
                if let originalManualSkills { selectedSkillNames = originalManualSkills }
            }
        } catch {
            rollbackOptimisticMessages(restoring: originalDraft)
            if let originalManualSkills { selectedSkillNames = originalManualSkills }
            errorMessage = error.userFacingMessage
            if error.isUnauthorized { await onUnauthorized() }
            finishOperation(operationID)
        }
    }

    /// The admission POST lost to an independently-proven active v2 epoch.
    /// Preserve the user's unsent draft and attach only after reconciling the
    /// exact winner. This path intentionally never replays the losing POST or
    /// treats the winner as evidence that the original message was accepted.
    private func adoptWinnerHandoff(
        _ handle: GenerationHandle,
        originalDraft: String?,
        operationID: UUID
    ) async {
        guard activeOperationID == operationID,
              handle.profileID == profileID,
              handle.accountID == accountID else { return }

        removeLosingOptimisticMessages(restoring: originalDraft)
        if handle.conversationID != conversation.id {
            guard promoteLocalConversation(to: handle.conversationID) else {
                errorMessage = "The server answered for another chat. Your text is back in the message box."
                finishOperation(operationID)
                return
            }
            let shouldContinue = await hydrateConversationRouting(
                conversationID: handle.conversationID,
                surfaceFailure: false
            )
            guard shouldContinue,
                  activeOperationID == operationID,
                  conversation.id == handle.conversationID else { return }
        }
        if originalDraft != nil {
            await repository.saveDraft(draft, conversationID: conversation.id, accountID: accountID)
        }

        activeGeneration = handle
        // Keep a nonterminal local checkpoint visible while the first status
        // reconciliation is in flight. If that request fails, the existing
        // Resume control remains available instead of hiding the proven
        // winner behind a private handle.
        generationSnapshot = GenerationSnapshot(handle: handle, state: .reconciling)
        isStreaming = true
        isStopping = false
        // A Stop tap belonged to the request that lost admission; it must not
        // abort another client's already-existing generation.
        stopRequested = false

        do {
            let reconciled = try await repository.reconcile(handle)
            guard activeOperationID == operationID,
                  activeGeneration == handle else { return }
            apply(reconciled)
            errorMessage = "Another reply is already running in this chat. Your text is back in the message box."

            guard !reconciled.state.isTerminal else {
                await reloadAfterGeneration()
                guard activeOperationID == operationID,
                      activeGeneration == handle else { return }
                finishOperation(operationID)
                return
            }

            try await repository.resume(handle)
            guard activeOperationID == operationID,
                  activeGeneration == handle else { return }
            await consumeSnapshots(handle: handle, operationID: operationID)
        } catch is CancellationError {
            // A profile switch or explicit teardown owns the subsequent UI.
        } catch {
            guard activeOperationID == operationID,
                  activeGeneration == handle else { return }
            isStreaming = false
            isStopping = false
            stopRequested = false
            activeOperationID = nil
            sendTask = nil
            // Keep the exact proven handle installed. `retryRecovery()` can
            // resume it later; clearing it here would turn a transient
            // handoff/reconcile failure into an unrecoverable dead end.
            errorMessage = "The connection to a newer reply was lost. Your text is still in the message box. Tap Resume to continue the reply."
            if error.isUnauthorized { await onUnauthorized() }
        }
    }

    /// Terminal admission receipts have no live generation coordinates. Drop
    /// the placeholder assistant immediately and replace the conversation with
    /// server history. The admission receipt has already claimed this
    /// submission, so a transient refresh failure must *not* restore/re-send
    /// the draft (which could duplicate it).
    private func finishTerminalStart(
        conversationID: ConversationID,
        originalDraft: String?,
        originalManualSkills: [String]?,
        uploadIDs: [UUID],
        operationID: UUID,
        failure: GenerationFailure? = nil
    ) async {
        guard activeOperationID == operationID else { return }
        if conversationID != conversation.id {
            guard promoteLocalConversation(to: conversationID) else {
                rollbackOptimisticMessages(restoring: originalDraft)
                if let originalManualSkills { selectedSkillNames = originalManualSkills }
                errorMessage = "The server answered for another chat. Look at your chats before sending this again."
                finishOperation(operationID)
                return
            }
        }
        if let optimisticAssistantID {
            messages.removeAll { $0.id == optimisticAssistantID }
            self.optimisticAssistantID = nil
        }
        await uploadManager?.markAttached(ids: uploadIDs, conversationID: conversationID)
        await reload()
        guard activeOperationID == operationID,
              self.conversation.id == conversationID else { return }
        if let failure {
            if let refreshContext = errorMessage,
               routingState != .authoritative || historyState != .authoritative {
                errorMessage = "\(failure.message) \(refreshContext)"
            } else {
                errorMessage = failure.message
            }
        }
        finishOperation(operationID)
    }

    private func rollbackOptimisticMessages(restoring originalDraft: String?) {
        sendingUploadIDs = []
        let ids = Set([optimisticUserID, optimisticAssistantID].compactMap { $0 })
        // An unsent turn gives its thinking pick back with its draft.
        if pendingReasoning == nil, let optimisticUserID {
            pendingReasoning = messages.first { $0.id == optimisticUserID }?.reasoningOverride
        }
        messages.removeAll { ids.contains($0.id) }
        branchSelection = branchSelectionBeforeOptimisticSend ?? branchSelection
        reconcileBranchSelection()
        branchSelectionBeforeOptimisticSend = nil
        preferredBranchFocusID = nil
        preferredBranchFallbackID = nil
        historyState = .authoritative
        if let originalDraft {
            restoreDraft(originalDraft)
            draftChanged()
        }
    }

    private func removeLosingOptimisticMessages(restoring originalDraft: String?) {
        sendingUploadIDs = []
        let ids = Set([optimisticUserID, optimisticAssistantID].compactMap { $0 })
        // An unsent turn gives its thinking pick back with its draft.
        if pendingReasoning == nil, let optimisticUserID {
            pendingReasoning = messages.first { $0.id == optimisticUserID }?.reasoningOverride
        }
        messages.removeAll { ids.contains($0.id) }
        branchSelection = branchSelectionBeforeOptimisticSend ?? branchSelection
        reconcileBranchSelection()
        branchSelectionBeforeOptimisticSend = nil
        preferredBranchFocusID = nil
        preferredBranchFallbackID = nil
        optimisticUserID = nil
        optimisticAssistantID = nil
        // Cancel the debounced empty-draft save from `send()` before writing
        // the restored draft under the winner's (possibly promoted) identity.
        guard let originalDraft else { return }
        draftTask?.cancel()
        draftTask = nil
        restoreDraft(originalDraft)
    }

    /// What was typed while the message was leaving stays, below it.
    private func restoreDraft(_ original: String) {
        let newer = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        draft = newer.isEmpty || newer == original ? original : "\(original)\n\n\(draft)"
    }

    func finishOperation(_ operationID: UUID) {
        guard activeOperationID == operationID else { return }
        sendingUploadIDs = []
        thinkingTimes.finish(in: messages.first { $0.id == optimisticAssistantID }?.content ?? [])
        activeOperationID = nil
        admittedComparison = nil
        let recovers = recoveryPostponed && activeGeneration == nil
        recoveryPostponed = false
        activeGeneration = nil
        optimisticUserID = nil
        optimisticAssistantID = nil
        branchSelectionBeforeOptimisticSend = nil
        preferredBranchFocusID = nil
        preferredBranchFallbackID = nil
        isStreaming = false
        isStopping = false
        stopRequested = false
        isRespondingToInteraction = false
        respondingInteractionKey = nil
        steeringOperation = nil
        uncertainSteering = nil
        interactionTask?.cancel()
        interactionTask = nil
        sendTask = nil
        stopTask?.cancel()
        stopTask = nil
        sendPendingDraft()
        if recovers { Task { await recoverGenerationIfNeeded() } }
    }
}
