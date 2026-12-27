import DesignKit
import Foundation
import LibreChatDomain
import LibreChatProtocol

extension ChatModel {
    /// A prompt resubmit is a new generation branch, not an edit of persisted
    /// history. Only an exact plain-text user turn on the selected branch is
    /// eligible.
    func promptResubmitSelection(for messageID: MessageID) -> PromptResubmitSelection? {
        makePromptResubmitSelection(for: messageID, requiringIdleAdmission: true)
    }

    @discardableResult
    func editPromptAndResubmit(
        _ selection: PromptResubmitSelection,
        text: String
    ) async throws -> PromptResubmitAdmissionResult {
        guard promptResubmitOperation == nil else {
            throw PromptResubmitPresentationError.operationInProgress
        }
        guard let current = makePromptResubmitSelection(
            for: selection.sourceMessageID,
            requiringIdleAdmission: true
        ) else {
            throw PromptResubmitPresentationError.unavailable
        }
        guard current == selection else {
            throw PromptResubmitPresentationError.stale
        }
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw PromptResubmitPresentationError.blankText
        }
        guard text.utf16.count <= MessageEditRequest.maximumTextUTF16Length else {
            throw PromptResubmitPresentationError.textTooLong
        }

        let operation = PromptResubmitOperationKey(
            id: UUID(),
            profileID: profileID,
            accountID: accountID,
            conversationID: conversation.id,
            sourceMessageID: selection.sourceMessageID,
            sourceParentMessageID: selection.sourceParentMessageID,
            baselineText: selection.baselineText,
            submittedText: text,
            clientRequestID: UUID(),
            clientMessageID: MessageID(rawValue: UUID().uuidString)
        )
        promptResubmitOperation = operation
        defer {
            if promptResubmitOperation == operation {
                promptResubmitOperation = nil
                sendPendingDraft()
            }
        }

        do {
            let outcome = try await repository.send(ChatRequest(
                profileID: profileID,
                accountID: accountID,
                conversation: conversation,
                parentMessageID: operation.sourceParentMessageID,
                text: text,
                attachments: [],
                clientRequestID: operation.clientRequestID,
                clientMessageID: operation.clientMessageID,
                action: .editPromptAndResubmit(sourceUserMessageID: operation.sourceMessageID),
                // The replacement is a sibling of the source, so it cannot inherit
                // the source's level; carry it while the current model offers it.
                reasoningOverride: messages.first { $0.id == operation.sourceMessageID }?.reasoningOverride.flatMap {
                    thinkingSettingTarget == thinkingTarget && thinkingSetting?.supports($0) == true ? $0 : nil
                },
                codeApprovalMode: submittedCodeApprovalMode,
                codeWorkspace: codeWorkspaceSubmission
            ))
            try Task.checkCancellation()
            try requireCurrentPromptResubmit(operation)

            switch outcome {
            case let .streaming(handle):
                guard owns(handle),
                      handle.clientRequestID == operation.clientRequestID else {
                    throw PromptResubmitPresentationError.invalidAdmission
                }
                acceptStreamingPromptResubmit(
                    handle: handle,
                    operation: operation,
                    text: text
                )
                return .streaming

            case let .settled(conversationID):
                guard conversationID == operation.conversationID else {
                    throw PromptResubmitPresentationError.invalidAdmission
                }
                try await reloadPromptResubmitHistory(focusing: operation)
                return .settled

            case let .aborted(conversationID):
                guard conversationID == operation.conversationID else {
                    throw PromptResubmitPresentationError.invalidAdmission
                }
                try await reloadPromptResubmitHistory(focusing: operation)
                return .aborted

            case let .failed(conversationID, failure):
                guard conversationID == operation.conversationID else {
                    throw PromptResubmitPresentationError.invalidAdmission
                }
                try await reloadPromptResubmitHistory(focusing: operation)
                errorMessage = failure.message
                return .failed

            case let .handoff(handle):
                guard owns(handle) else {
                    throw PromptResubmitPresentationError.invalidAdmission
                }
                try await attachPromptResubmitWinner(handle, operation: operation)
                throw PromptResubmitPresentationError.handoff
            }
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as PromptResubmitPresentationError {
            throw error
        } catch {
            if error.isUnauthorized {
                historyState = .unavailable
                installMessages([])
                isShowingCache = false
                await onUnauthorized()
            } else {
                // Admission failures can be ambiguous. The user must refresh
                // and explicitly reopen this action; this method never reposts.
                historyState = .notCurrent
            }
            throw error
        }
    }

    private func makePromptResubmitSelection(
        for messageID: MessageID,
        requiringIdleAdmission: Bool
    ) -> PromptResubmitSelection? {
        guard state == .loaded,
              historyState == .authoritative,
              routingState == .authoritative,
              canGenerateRemotely(),
              Self.hasUsableTarget(conversation),
              !conversation.id.isLocalDraft,
              isCodeWorkspaceReady,
              !isStreaming,
              !isStopping,
              !isRespondingToInteraction,
              activeGeneration == nil,
              activeOperationID == nil,
              !isMutatingMessage,
              uploads.isEmpty,
              generationSnapshot?.pendingInteraction == nil,
              hasValidMessageTree,
              responseRegenerationOperation == nil,
              (!requiringIdleAdmission || promptResubmitOperation == nil) else { return nil }
        return currentPromptResubmitSource(for: messageID, requiringVisibleBranch: true)
    }

    private func currentPromptResubmitSource(
        for messageID: MessageID,
        requiringVisibleBranch: Bool
    ) -> PromptResubmitSelection? {
        let candidateMessages = requiringVisibleBranch ? visibleMessages : messages
        guard hasValidMessageTree,
              let message = candidateMessages.first(where: { $0.id == messageID }),
              message.conversationID == conversation.id,
              !Self.isUnsavedMessageID(message.id),
              message.isUnfinished != true,
              case .user = message.author,
              message.content.count == 1,
              case let .text(sourceText) = message.content[0],
              message.editableTextCatalog.count == 1,
              case .primaryText = message.editableTextCatalog[0].location,
              message.editableTextCatalog[0].text == sourceText,
              message.manualSkills?.isEmpty ?? true,
              message.quotes?.isEmpty ?? true,
              message.citationAttachments.isEmpty,
              message.artifactCatalog.isEmpty,
              let siblingSelection = messageTree.siblings(containing: message.id),
              siblingSelection.selectedMessage.id == message.id else { return nil }

        let text = sourceText
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              message.rawPlainText == text,
              !Self.containsRawCitationMarker(in: text),
              CitationMarkerResolver.resolve(
                text,
                sources: CitationSourceCatalog(attachments: [])
              ).cleanedText == text,
              ArtifactParser.parse(messageID: message.id, text: text)
                .nextDocumentOrderIndex == 0 else { return nil }

        if let endpoint = message.endpoint,
           endpoint != conversation.target?.endpoint { return nil }
        if let model = message.model,
           model != conversation.target?.model { return nil }

        return PromptResubmitSelection(
            conversationID: conversation.id,
            sourceMessageID: message.id,
            sourceParentMessageID: siblingSelection.parentMessageID,
            baselineText: text
        )
    }

    private func requireCurrentPromptResubmit(
        _ operation: PromptResubmitOperationKey
    ) throws {
        guard promptResubmitOperation == operation,
              profileID == operation.profileID,
              accountID == operation.accountID,
              conversation.id == operation.conversationID else {
            throw PromptResubmitPresentationError.stale
        }
        guard let current = currentPromptResubmitSource(
            for: operation.sourceMessageID,
            requiringVisibleBranch: false
        ),
              current.sourceParentMessageID == operation.sourceParentMessageID,
              current.baselineText == operation.baselineText else {
            throw PromptResubmitPresentationError.stale
        }
    }

    private func acceptStreamingPromptResubmit(
        handle: GenerationHandle,
        operation: PromptResubmitOperationKey,
        text: String
    ) {
        let localAssistantID = MessageID(rawValue: "local-assistant-\(UUID().uuidString)")
        let generationOperationID = UUID()
        messages.append(ChatMessage(
            id: operation.clientMessageID,
            conversationID: operation.conversationID,
            parentMessageID: operation.sourceParentMessageID,
            content: [.text(text)],
            author: .user,
            model: conversation.model,
            endpoint: conversation.target?.endpoint,
            createdAt: now()
        ))
        messages.append(ChatMessage(
            id: localAssistantID,
            conversationID: operation.conversationID,
            parentMessageID: operation.clientMessageID,
            content: [.text("")],
            author: .assistant(name: conversation.model ?? "Assistant"),
            model: conversation.model,
            endpoint: conversation.target?.endpoint,
            createdAt: now()
        ))
        branchSelection[
            operation.sourceParentMessageID.map(MessageTree.BranchParent.message) ?? .root
        ] = operation.clientMessageID
        branchSelection[.message(operation.clientMessageID)] = localAssistantID
        searchedMessageID = nil
        preferredBranchFocusID = operation.clientMessageID
        preferredBranchFallbackID = operation.sourceParentMessageID
        optimisticUserID = operation.clientMessageID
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

    private func reloadPromptResubmitHistory(
        focusing operation: PromptResubmitOperationKey
    ) async throws {
        let history = try await repository.messages(conversationID: operation.conversationID)
        try Task.checkCancellation()
        try requireCurrentPromptResubmit(operation)
        let tree = MessageTree(messages: history)
        guard history.allSatisfy({ $0.conversationID == operation.conversationID }),
              tree.isStructurallyValid,
              tree.siblings(containing: operation.clientMessageID)?.parentMessageID
                == operation.sourceParentMessageID,
              history.contains(where: { message in
                  guard message.id == operation.clientMessageID,
                        message.rawPlainText == operation.submittedText,
                        case .user = message.author else { return false }
                  return true
              }) else {
            throw PromptResubmitPresentationError.invalidAdmission
        }

        searchedMessageID = nil
        preferredBranchFocusID = operation.clientMessageID
        preferredBranchFallbackID = operation.sourceParentMessageID
        installMessages(history)
        preferredBranchFocusID = nil
        preferredBranchFallbackID = nil
        historyState = .authoritative
        state = .loaded
        isShowingCache = false
    }

    private func attachPromptResubmitWinner(
        _ handle: GenerationHandle,
        operation: PromptResubmitOperationKey
    ) async throws {
        let generationOperationID = UUID()
        activeGeneration = handle
        activeOperationID = generationOperationID
        generationSnapshot = GenerationSnapshot(handle: handle, state: .reconciling)
        isStreaming = true
        isStopping = false
        stopRequested = false
        historyState = .notCurrent

        do {
            let snapshot = try await repository.reconcile(handle)
            try Task.checkCancellation()
            try requireCurrentPromptResubmit(operation)
            guard activeGeneration == handle,
                  activeOperationID == generationOperationID else {
                throw PromptResubmitPresentationError.stale
            }
            apply(snapshot)
            if snapshot.state.isTerminal {
                try await reloadWinnerHistory(operation: operation)
                guard activeGeneration == handle,
                      activeOperationID == generationOperationID else { return }
                finishOperation(generationOperationID)
                return
            }

            try await repository.resume(handle)
            try Task.checkCancellation()
            try requireCurrentPromptResubmit(operation)
            guard activeGeneration == handle,
                  activeOperationID == generationOperationID else {
                throw PromptResubmitPresentationError.stale
            }
            sendTask = Task { [weak self] in
                guard let self else { return }
                await self.consumeSnapshots(handle: handle, operationID: generationOperationID)
            }
        } catch {
            if activeGeneration == handle, activeOperationID == generationOperationID {
                isStreaming = false
                isStopping = false
                errorMessage = "The connection to a newer reply was lost. Close and refresh the chat before editing."
            }
            throw error
        }
    }

    private func reloadWinnerHistory(operation: PromptResubmitOperationKey) async throws {
        let history = try await repository.messages(conversationID: operation.conversationID)
        try Task.checkCancellation()
        guard promptResubmitOperation == operation,
              profileID == operation.profileID,
              accountID == operation.accountID,
              conversation.id == operation.conversationID,
              history.allSatisfy({ $0.conversationID == operation.conversationID }),
              MessageTree(messages: history).isStructurallyValid else {
            throw PromptResubmitPresentationError.invalidAdmission
        }
        installMessages(history)
        historyState = .authoritative
        state = .loaded
        isShowingCache = false
    }
}
