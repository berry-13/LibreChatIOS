import DesignKit
import Foundation
import LibreChatDomain
import LibreChatProtocol
import OSLog

extension ChatModel {
    func canBranchResponse(_ message: ChatMessage) -> Bool {
        guard !message.responseAgents.isEmpty, case .assistant = message.author,
              message.isUnfinished != true, !Self.isUnsavedMessageID(message.id),
              message.conversationID == conversation.id, !conversation.id.isLocalDraft,
              historyMutationIsIdle, canGenerateRemotely(),
              activeFollowUpItems.isEmpty, serverQueuedTurns.isEmpty else { return false }
        return visibleMessages.contains(message)
    }

    func branchResponse(_ message: ChatMessage, agentID: String) async {
        guard canBranchResponse(message), message.responseAgents.values.contains(agentID) else { return }
        branchingMessageID = message.id
        defer { branchingMessageID = nil }
        do {
            let id = try await repository.branchResponse(message, agentID: agentID, accountID: accountID)
            guard conversation.id == message.conversationID else { return }
            let history = try await repository.messages(conversationID: message.conversationID)
            guard conversation.id == message.conversationID else { return }
            guard !messages.contains(where: { $0.id == id }),
                  history.contains(where: { $0.id == id && $0.parentMessageID == message.parentMessageID }),
                  history.contains(where: { $0.id == message.id }),
                  MessageTree(messages: history).isStructurallyValid else {
                throw MessageEditPresentationError.invalidAuthoritativeHistory
            }
            comparison = nil
            keptMessageID = nil
            preferredBranchFocusID = id
            preferredBranchFallbackID = message.id
            installMessages(history)
            preferredBranchFocusID = nil
            preferredBranchFallbackID = nil
            errorMessage = nil
        } catch {
            guard conversation.id == message.conversationID else { return }
            if error.isUnauthorized {
                await handleUnauthorizedHydrationFailure(error)
                return
            }
            historyState = .notCurrent
            errorMessage = "Couldn’t confirm the new branch. Refresh the conversation before trying again."
        }
    }

    /// Returns edit actions only for exact text coordinates on the currently
    /// visible authoritative branch. Rendered indexes are never converted back
    /// into server content indexes here.
    func editableMessageTextSelections(for messageID: MessageID) -> [MessageTextEditSelection] {
        guard state == .loaded,
              historyState == .authoritative,
              !conversation.id.isLocalDraft,
              !isStreaming,
              !isStopping,
              !isRespondingToInteraction,
              activeGeneration == nil,
              activeOperationID == nil,
              !isMutatingMessage,
              promptResubmitOperation == nil,
              responseRegenerationOperation == nil,
              hasValidMessageTree,
              let message = visibleMessages.first(where: { $0.id == messageID }),
              message.conversationID == conversation.id,
              !Self.isUnsavedMessageID(message.id),
              message.isUnfinished != true else { return [] }

        var locations = Set<MessageTextLocation>()
        guard message.editableTextCatalog.allSatisfy({ locations.insert($0.location).inserted }) else {
            return []
        }

        let hasDescendants = !messageTree.children(of: message.id).isEmpty
        return message.editableTextCatalog.compactMap { editable in
            if case let .contentPart(index, _) = editable.location, index < 0 { return nil }
            guard ArtifactParser.parse(messageID: message.id, text: editable.text)
                .nextDocumentOrderIndex == 0 else { return nil }
            guard CitationMarkerResolver.resolve(
                editable.text,
                sources: CitationSourceCatalog(attachments: message.citationAttachments)
            ).cleanedText == editable.text,
                  !Self.containsRawCitationMarker(in: editable.text) else { return nil }

            return MessageTextEditSelection(
                coordinate: MessageTextCoordinate(
                    conversationID: conversation.id,
                    messageID: message.id,
                    location: editable.location
                ),
                originalText: editable.text,
                title: Self.messageEditTitle(author: message.author, location: editable.location),
                hasDescendants: hasDescendants
            )
        }
    }

    /// Saves one persisted text slot and installs the repository's complete,
    /// authoritative graph. There is deliberately no optimistic message edit
    /// and no retry of the mutation.
    @discardableResult
    func saveMessageEdit(
        _ selection: MessageTextEditSelection,
        text: String
    ) async throws -> MessageEditResolution {
        guard !isMutatingMessage else {
            throw MessageEditPresentationError.operationInProgress
        }
        guard let current = editableMessageTextSelections(for: selection.coordinate.messageID)
            .first(where: { $0.coordinate == selection.coordinate }) else {
            throw MessageEditPresentationError.unavailable
        }
        guard current.originalText == selection.originalText else {
            throw MessageEditPresentationError.stale
        }

        let operation = MessageEditOperationKey(
            id: UUID(),
            profileID: profileID,
            accountID: accountID,
            conversationID: conversation.id,
            coordinate: selection.coordinate,
            baselineText: selection.originalText
        )
        messageEditOperation = operation
        defer {
            if messageEditOperation == operation { messageEditOperation = nil }
        }

        do {
            let result = try await repository.saveMessageEdit(MessageEditRequest(
                profileID: profileID,
                accountID: accountID,
                coordinate: selection.coordinate,
                text: text
            ))
            try Task.checkCancellation()
            guard messageEditOperation == operation,
                  profileID == operation.profileID,
                  accountID == operation.accountID,
                  conversation.id == operation.conversationID,
                  result.coordinate == operation.coordinate,
                  Self.isExactAuthoritativeHistory(
                    result.authoritativeHistory,
                    coordinate: operation.coordinate,
                    expectedText: text
                  ) else {
                throw MessageEditPresentationError.invalidAuthoritativeHistory
            }
            installMessages(result.authoritativeHistory)
            historyState = .authoritative
            state = .loaded
            isShowingCache = false
            errorMessage = nil
            return result.resolution
        } catch is CancellationError {
            throw CancellationError()
        } catch let MessageEditError.ambiguous(ambiguity) {
            historyState = .notCurrent
            if ambiguity.reason == .authoritativeMismatch {
                await installVerifiedAmbiguousHistory(ambiguity, operation: operation)
            }
            throw MessageEditError.ambiguous(ambiguity)
        } catch {
            if error.isUnauthorized {
                historyState = .unavailable
                installMessages([])
                isShowingCache = false
                await onUnauthorized()
            } else if case let LibreChatProtocolError.httpStatus(status, _, _) = error,
                      status == 400 || status == 404 {
                historyState = .notCurrent
            }
            throw error
        }
    }

    func restoreBranchSelection(
        _ preserved: [MessageTree.BranchParent: MessageID]
    ) {
        preferredBranchFocusID = nil
        preferredBranchFallbackID = nil
        let tree = messageTree
        branchSelection = tree.validSelections(from: preserved)
        // What the person chose since then stays.
        if let kept = keptMessageID.flatMap(tree.selections(focusing:)) {
            branchSelection.merge(kept) { _, kept in kept }
        }
    }

    private static func messageEditTitle(
        author: MessageAuthor,
        location: MessageTextLocation
    ) -> String {
        switch location {
        case .primaryText:
            if case .user = author { return "Edit saved message text" }
            return "Edit saved response text"
        case let .contentPart(index, kind):
            return switch kind {
            case .text: "Edit text part \(index + 1)"
            case .reasoning: "Edit reasoning part \(index + 1)"
            }
        }
    }

    private static func isExactAuthoritativeHistory(
        _ history: [ChatMessage],
        coordinate: MessageTextCoordinate,
        expectedText: String
    ) -> Bool {
        guard history.allSatisfy({ $0.conversationID == coordinate.conversationID }),
              MessageTree(messages: history).isStructurallyValid else {
            return false
        }
        let messages = history.filter { $0.id == coordinate.messageID }
        guard messages.count == 1 else { return false }
        let texts = messages[0].editableTextCatalog.filter { $0.location == coordinate.location }
        return texts.count == 1 && texts[0].text == expectedText
    }

    static func isExactAuthoritativeFeedbackHistory(
        _ history: [ChatMessage],
        coordinate: MessageFeedbackCoordinate,
        expected: MessageFeedback?
    ) -> Bool {
        guard history.allSatisfy({ $0.conversationID == coordinate.conversationID }),
              MessageTree(messages: history).isStructurallyValid else {
            return false
        }
        let matches = history.filter { $0.id == coordinate.messageID }
        return matches.count == 1 && matches[0].feedback == expected
    }

    private func installVerifiedAmbiguousHistory(
        _ ambiguity: RecoverableMessageEditAmbiguity,
        operation: MessageEditOperationKey
    ) async {
        guard ambiguity.coordinate == operation.coordinate else { return }
        do {
            let cached = try await repository.cachedMessages(conversationID: operation.conversationID)
            try Task.checkCancellation()
            guard messageEditOperation == operation,
                  profileID == operation.profileID,
                  accountID == operation.accountID,
                  conversation.id == operation.conversationID,
                  cached.allSatisfy({ $0.conversationID == operation.conversationID }),
                  MessageTree(messages: cached).isStructurallyValid else { return }

            let matchingMessages = cached.filter { $0.id == operation.coordinate.messageID }
            guard matchingMessages.count <= 1 else { return }
            let matchingTexts = matchingMessages.first?.editableTextCatalog.filter {
                $0.location == operation.coordinate.location
            } ?? []
            guard matchingTexts.count <= 1 else { return }
            if let authoritativeText = ambiguity.authoritativeText {
                guard matchingTexts.first?.text == authoritativeText else { return }
            } else {
                guard matchingTexts.isEmpty else { return }
            }

            installMessages(cached)
            historyState = .authoritative
            state = .loaded
            isShowingCache = false
        } catch is CancellationError {
            return
        } catch {
            AppLog.persistence.error("Authoritative message-edit cache validation failed.")
        }
    }
}
