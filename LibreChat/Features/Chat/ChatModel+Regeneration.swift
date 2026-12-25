import DesignKit
import Foundation
import LibreChatDomain
import LibreChatProtocol

extension ChatModel {
    /// Returns a regeneration action only for the exact selected assistant
    /// response and its persisted user parent in the authoritative graph.
    func responseRegenerationSelection(
        for messageID: MessageID
    ) -> ResponseRegenerationSelection? {
        makeResponseRegenerationSelection(
            for: messageID,
            requiringVisibleBranch: true,
            requiringIdleAdmission: true
        )
    }

    /// Starts one response-regeneration admission. There is deliberately no
    /// optimistic response until the repository grants this request a live
    /// generation handle, and this method never repeats a failed POST.
    @discardableResult
    func regenerateResponse(
        _ selection: ResponseRegenerationSelection
    ) async throws -> ResponseRegenerationAdmissionResult {
        guard responseRegenerationOperation == nil else {
            throw ResponseRegenerationPresentationError.operationInProgress
        }
        guard let current = makeResponseRegenerationSelection(
            for: selection.targetAssistantMessageID,
            requiringVisibleBranch: true,
            requiringIdleAdmission: true
        ) else {
            let sourceIsUnchanged = messages.first(where: {
                $0.id == selection.sourceUserMessageID
            }) == selection.sourceUserMessage
            let responseIsUnchanged = messages.first(where: {
                $0.id == selection.targetAssistantMessageID
            }) == selection.targetAssistantMessage
            if !sourceIsUnchanged
                || !responseIsUnchanged
                || conversation.target != selection.conversationTarget {
                throw ResponseRegenerationPresentationError.stale
            }
            throw ResponseRegenerationPresentationError.unavailable
        }
        guard current == selection else {
            throw ResponseRegenerationPresentationError.stale
        }

        let tree = messageTree
        guard let sourceSelection = tree.siblings(containing: selection.sourceUserMessageID),
              let assistantSelection = tree.siblings(
                containing: selection.targetAssistantMessageID
              ),
              assistantSelection.parentMessageID == selection.sourceUserMessageID else {
            throw ResponseRegenerationPresentationError.stale
        }
        let operation = ResponseRegenerationOperationKey(
            id: UUID(),
            profileID: profileID,
            accountID: accountID,
            conversationID: conversation.id,
            conversationTarget: selection.conversationTarget,
            sourceUserMessage: selection.sourceUserMessage,
            sourceParentMessageID: sourceSelection.parentMessageID,
            targetAssistantMessage: selection.targetAssistantMessage,
            preAdmissionAssistantSiblingIDs: Set(assistantSelection.siblings.map(\.id)),
            preservedTargetSubtree: responseSubtree(
                rootedAt: selection.targetAssistantMessageID,
                tree: tree
            ),
            clientRequestID: UUID(),
            clientMessageID: MessageID(rawValue: UUID().uuidString)
        )
        responseRegenerationOperation = operation
        defer {
            if responseRegenerationOperation == operation {
                responseRegenerationOperation = nil
                sendPendingDraft()
            }
        }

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
                parentMessageID: operation.sourceParentMessageID,
                text: operation.sourceUserMessage.rawPlainText,
                attachments: [],
                manualSkills: operation.sourceUserMessage.manualSkills ?? [],
                expectedPredecessorCreatedAt: expectedPredecessorCreatedAt,
                clientRequestID: operation.clientRequestID,
                clientMessageID: operation.clientMessageID,
                action: .regenerateResponse(
                    sourceUserMessageID: operation.sourceUserMessage.id,
                    targetAssistantMessageID: operation.targetAssistantMessage.id
                ),
                // The source turn's level, while the current model still offers it.
                reasoningOverride: operation.sourceUserMessage.reasoningOverride.flatMap {
                    thinkingSettingTarget == thinkingTarget && thinkingSetting?.supports($0) == true ? $0 : nil
                },
                codeApprovalMode: submittedCodeApprovalMode,
                codeWorkspace: codeWorkspaceSubmission
            ))
            try Task.checkCancellation()
            try requireCurrentResponseRegeneration(operation)

            switch outcome {
            case let .streaming(handle):
                guard owns(handle),
                      handle.clientRequestID == operation.clientRequestID else {
                    throw ResponseRegenerationPresentationError.invalidAdmission
                }
                acceptStreamingResponseRegeneration(handle: handle, operation: operation)
                return .streaming

            case let .settled(conversationID):
                guard conversationID == operation.conversationID else {
                    throw ResponseRegenerationPresentationError.invalidAdmission
                }
                try await reloadResponseRegenerationHistory(focusing: operation)
                return .settled

            case let .aborted(conversationID):
                guard conversationID == operation.conversationID else {
                    throw ResponseRegenerationPresentationError.invalidAdmission
                }
                try await reloadResponseRegenerationHistory(focusing: operation)
                return .aborted

            case let .failed(conversationID, failure):
                guard conversationID == operation.conversationID else {
                    throw ResponseRegenerationPresentationError.invalidAdmission
                }
                try await reloadResponseRegenerationHistory(focusing: operation)
                errorMessage = failure.message
                return .failed

            case let .handoff(handle):
                guard owns(handle),
                      handle.clientRequestID != operation.clientRequestID else {
                    throw ResponseRegenerationPresentationError.invalidAdmission
                }
                try await attachResponseRegenerationWinner(handle, operation: operation)
                throw ResponseRegenerationPresentationError.handoff
            }
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as ResponseRegenerationPresentationError {
            if error == .invalidAdmission || error == .ambiguousAuthoritativeHistory {
                historyState = .notCurrent
            }
            throw error
        } catch {
            if error.isUnauthorized {
                historyState = .unavailable
                installMessages([])
                isShowingCache = false
                await onUnauthorized()
            } else {
                // Admission may have reached the server. Never repeat it from
                // this operation; require an authoritative refresh and a new
                // explicit user action.
                historyState = .notCurrent
            }
            throw error
        }
    }

    private func makeResponseRegenerationSelection(
        for messageID: MessageID,
        requiringVisibleBranch: Bool,
        requiringIdleAdmission: Bool
    ) -> ResponseRegenerationSelection? {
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
              promptResubmitOperation == nil,
              uploads.isEmpty,
              generationSnapshot?.pendingInteraction == nil,
              hasValidMessageTree,
              (!requiringIdleAdmission || responseRegenerationOperation == nil) else {
            return nil
        }
        return currentResponseRegenerationSelection(
            for: messageID,
            requiringVisibleBranch: requiringVisibleBranch
        )
    }

    private func currentResponseRegenerationSelection(
        for messageID: MessageID,
        requiringVisibleBranch: Bool
    ) -> ResponseRegenerationSelection? {
        guard let target = conversation.target else { return nil }
        let candidateMessages = requiringVisibleBranch ? visibleMessages : messages
        guard hasValidMessageTree,
              let assistant = candidateMessages.first(where: { $0.id == messageID }),
              assistant.conversationID == conversation.id,
              !Self.isUnsavedMessageID(assistant.id),
              assistant.isUnfinished != true,
              assistant.finishReason?.lowercased() != "error",
              case .assistant = assistant.author,
              !assistant.content.isEmpty,
              assistant.content.allSatisfy({ content in
                  if case .text = content { return true }
                  return false
              }),
              assistant.manualSkills?.isEmpty ?? true,
              assistant.quotes?.isEmpty ?? true,
              assistant.citationAttachments.isEmpty,
              assistant.artifactCatalog.isEmpty,
              let assistantSelection = messageTree.siblings(containing: assistant.id),
              assistantSelection.selectedMessage.id == assistant.id,
              let sourceUserMessageID = assistantSelection.parentMessageID,
              let source = messages.first(where: { $0.id == sourceUserMessageID }),
              source.conversationID == conversation.id,
              !Self.isUnsavedMessageID(source.id),
              source.isUnfinished != true,
              case .user = source.author,
              source.content.count == 1,
              case let .text(sourceText) = source.content[0],
              !sourceText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              source.rawPlainText == sourceText,
              source.editableTextCatalog.count == 1,
              source.editableTextCatalog[0].location == .primaryText,
              source.editableTextCatalog[0].text == sourceText,
              source.manualSkills?.isEmpty ?? true,
              source.quotes?.isEmpty ?? true,
              source.citationAttachments.isEmpty,
              source.artifactCatalog.isEmpty,
              messageTree.siblings(containing: source.id) != nil,
              !Self.containsRawCitationMarker(in: sourceText),
              CitationMarkerResolver.resolve(
                sourceText,
                sources: CitationSourceCatalog(attachments: [])
              ).cleanedText == sourceText,
              ArtifactParser.parse(messageID: source.id, text: sourceText)
                .nextDocumentOrderIndex == 0,
              Self.hasCompatibleRegenerationRouting(source, target: target),
              Self.hasCompatibleRegenerationRouting(assistant, target: target) else {
            return nil
        }

        let presentation = ComposerExecutionSummaryPresentation(
            targetSpec: executionTargetSpec,
            model: executionTargetModel,
            selectedAgentOrAssistant: executionSelectedAgentOrAssistant,
            endpoint: executionTargetEndpoint,
            attachmentCount: 0,
            attachmentState: nil,
            serverHost: nil
        )
        return ResponseRegenerationSelection(
            conversationID: conversation.id,
            sourceUserMessageID: source.id,
            targetAssistantMessageID: assistant.id,
            sourceUserMessage: source,
            targetAssistantMessage: assistant,
            conversationTarget: target,
            targetLabel: presentation.target
        )
    }

    private static func hasCompatibleRegenerationRouting(
        _ message: ChatMessage,
        target: ConversationTarget
    ) -> Bool {
        if let endpoint = message.endpoint,
           !endpoint.isEmpty,
           endpoint != target.endpoint {
            return false
        }
        if let model = message.model,
           !model.isEmpty,
           let targetModel = target.model,
           model != targetModel {
            return false
        }
        return true
    }

    private func requireCurrentResponseRegeneration(
        _ operation: ResponseRegenerationOperationKey
    ) throws {
        guard responseRegenerationOperation == operation,
              profileID == operation.profileID,
              accountID == operation.accountID,
              conversation.id == operation.conversationID,
              conversation.target == operation.conversationTarget,
              let current = currentResponseRegenerationSelection(
                for: operation.targetAssistantMessage.id,
                requiringVisibleBranch: false
              ),
              current.sourceUserMessage == operation.sourceUserMessage,
              current.targetAssistantMessage == operation.targetAssistantMessage,
              messageTree.siblings(containing: operation.sourceUserMessage.id)?.parentMessageID
                == operation.sourceParentMessageID,
              responseSubtree(
                rootedAt: operation.targetAssistantMessage.id,
                tree: messageTree
              ) == operation.preservedTargetSubtree else {
            throw ResponseRegenerationPresentationError.stale
        }
    }

    private func responseSubtree(
        rootedAt messageID: MessageID,
        tree: MessageTree
    ) -> [ChatMessage] {
        guard tree.isStructurallyValid,
              let root = messages.first(where: { $0.id == messageID }) else { return [] }
        var result = [root]
        var nextIndex = 0
        while nextIndex < result.count {
            let parent = result[nextIndex]
            result.append(contentsOf: tree.children(of: parent.id))
            nextIndex += 1
        }
        return result
    }

    private func acceptStreamingResponseRegeneration(
        handle: GenerationHandle,
        operation: ResponseRegenerationOperationKey
    ) {
        let localAssistantID = MessageID(rawValue: "local-assistant-\(UUID().uuidString)")
        let generationOperationID = UUID()
        messages.append(ChatMessage(
            id: localAssistantID,
            conversationID: operation.conversationID,
            parentMessageID: operation.sourceUserMessage.id,
            content: [.text("")],
            author: .assistant(name: conversation.model ?? "Assistant"),
            model: conversation.model,
            endpoint: conversation.target?.endpoint,
            createdAt: now()
        ))
        branchSelection[.message(operation.sourceUserMessage.id)] = localAssistantID
        preferredBranchFocusID = localAssistantID
        preferredBranchFallbackID = operation.sourceUserMessage.id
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

    private func reloadResponseRegenerationHistory(
        focusing operation: ResponseRegenerationOperationKey
    ) async throws {
        let history = try await repository.messages(conversationID: operation.conversationID)
        try Task.checkCancellation()
        try requireCurrentResponseRegeneration(operation)
        let tree = MessageTree(messages: history)
        guard history.allSatisfy({ $0.conversationID == operation.conversationID }),
              tree.isStructurallyValid,
              history.first(where: { $0.id == operation.sourceUserMessage.id })
                == operation.sourceUserMessage,
              history.first(where: { $0.id == operation.targetAssistantMessage.id })
                == operation.targetAssistantMessage,
              tree.siblings(containing: operation.sourceUserMessage.id)?.parentMessageID
                == operation.sourceParentMessageID,
              let assistantSiblings = tree.siblings(
                containing: operation.targetAssistantMessage.id
              ),
              assistantSiblings.parentMessageID == operation.sourceUserMessage.id,
              operation.preAdmissionAssistantSiblingIDs.isSubset(
                of: Set(assistantSiblings.siblings.map(\.id))
              ),
              operation.preservedTargetSubtree.allSatisfy({ baseline in
                  history.first(where: { $0.id == baseline.id }) == baseline
              }) else {
            throw ResponseRegenerationPresentationError.ambiguousAuthoritativeHistory
        }

        let candidates = assistantSiblings.siblings.filter { message in
            guard !operation.preAdmissionAssistantSiblingIDs.contains(message.id),
                  !Self.isUnsavedMessageID(message.id),
                  message.isUnfinished != true,
                  case .assistant = message.author else { return false }
            return true
        }
        guard candidates.count == 1, let accepted = candidates.first else {
            throw ResponseRegenerationPresentationError.ambiguousAuthoritativeHistory
        }

        preferredBranchFocusID = accepted.id
        preferredBranchFallbackID = operation.sourceUserMessage.id
        installMessages(history)
        preferredBranchFocusID = nil
        preferredBranchFallbackID = nil
        historyState = .authoritative
        state = .loaded
        isShowingCache = false
    }

    private func attachResponseRegenerationWinner(
        _ handle: GenerationHandle,
        operation: ResponseRegenerationOperationKey
    ) async throws {
        let generationOperationID = UUID()
        let preservedBranchSelection = branchSelection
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
            try requireCurrentResponseRegeneration(operation)
            guard activeGeneration == handle,
                  activeOperationID == generationOperationID else {
                throw ResponseRegenerationPresentationError.stale
            }
            apply(snapshot)
            restoreBranchSelection(preservedBranchSelection)
            if snapshot.state.isTerminal {
                try await reloadResponseRegenerationWinnerHistory(
                    operation: operation,
                    preserving: preservedBranchSelection
                )
                guard activeGeneration == handle,
                      activeOperationID == generationOperationID else { return }
                finishOperation(generationOperationID)
                return
            }

            try await repository.resume(handle)
            try Task.checkCancellation()
            guard responseRegenerationOperation == operation,
                  activeGeneration == handle,
                  activeOperationID == generationOperationID else {
                throw ResponseRegenerationPresentationError.stale
            }
            sendTask = Task { [weak self] in
                guard let self else { return }
                await self.consumeSnapshots(
                    handle: handle,
                    operationID: generationOperationID,
                    preservingBranchSelection: preservedBranchSelection
                )
            }
        } catch {
            if activeGeneration == handle, activeOperationID == generationOperationID {
                isStreaming = false
                isStopping = false
                restoreBranchSelection(preservedBranchSelection)
                errorMessage = "Connection to the newer response paused. Refresh before regenerating again."
            }
            throw error
        }
    }

    private func reloadResponseRegenerationWinnerHistory(
        operation: ResponseRegenerationOperationKey,
        preserving branchSelection: [MessageTree.BranchParent: MessageID]
    ) async throws {
        let history = try await repository.messages(conversationID: operation.conversationID)
        try Task.checkCancellation()
        let tree = MessageTree(messages: history)
        guard responseRegenerationOperation == operation,
              profileID == operation.profileID,
              accountID == operation.accountID,
              conversation.id == operation.conversationID,
              history.allSatisfy({ $0.conversationID == operation.conversationID }),
              tree.isStructurallyValid,
              history.first(where: { $0.id == operation.sourceUserMessage.id })
                == operation.sourceUserMessage,
              history.first(where: { $0.id == operation.targetAssistantMessage.id })
                == operation.targetAssistantMessage else {
            throw ResponseRegenerationPresentationError.invalidAdmission
        }
        installMessages(history)
        restoreBranchSelection(branchSelection)
        historyState = .authoritative
        state = .loaded
        isShowingCache = false
    }
}
