import DesignKit
import Foundation
import LibreChatDomain
import LibreChatProtocol

extension ChatModel {
    func messageFeedbackSelection(
        for messageID: MessageID,
        suggestedRating: MessageFeedbackRating
    ) -> MessageFeedbackSelection? {
        guard state == .loaded,
              !conversation.id.isLocalDraft,
              !isStreaming,
              activeGeneration == nil,
              !isMutatingMessage,
              messageFeedbackOperation == nil,
              promptResubmitOperation == nil,
              responseRegenerationOperation == nil,
              conversationForkOperation == nil,
              steeringOperation == nil,
              followUpOperation == nil,
              !isRespondingToInteraction,
              historyState == .authoritative,
              hasValidMessageTree,
              !uncertainFeedbackTargets.contains(messageID),
              let message = visibleMessages.first(where: { $0.id == messageID }),
              message.conversationID == conversation.id,
              !Self.isUnsavedMessageID(message.id),
              message.isUnfinished != true,
              case .assistant = message.author else { return nil }
        return MessageFeedbackSelection(
            profileID: profileID,
            accountID: accountID,
            coordinate: MessageFeedbackCoordinate(
                conversationID: conversation.id,
                messageID: message.id
            ),
            currentFeedback: message.feedback,
            suggestedRating: message.feedback?.rating ?? suggestedRating
        )
    }

    @discardableResult
    func updateMessageFeedback(
        _ selection: MessageFeedbackSelection,
        feedback: MessageFeedback?
    ) async throws -> MessageFeedbackResolution {
        guard messageFeedbackOperation == nil else {
            throw MessageFeedbackError.unavailable
        }
        guard let current = messageFeedbackSelection(
            for: selection.coordinate.messageID,
            suggestedRating: selection.suggestedRating
        ),
              current.profileID == selection.profileID,
              current.accountID == selection.accountID,
              current.coordinate == selection.coordinate,
              current.currentFeedback == selection.currentFeedback else {
            throw MessageFeedbackError.unavailable
        }

        let operation = MessageFeedbackOperationKey(
            id: UUID(),
            profileID: profileID,
            accountID: accountID,
            conversationID: conversation.id,
            messageID: selection.coordinate.messageID,
            baselineFeedback: selection.currentFeedback,
            submittedFeedback: feedback
        )
        messageFeedbackOperation = operation
        defer {
            if messageFeedbackOperation == operation { messageFeedbackOperation = nil }
        }

        do {
            let result = try await repository.updateMessageFeedback(MessageFeedbackRequest(
                profileID: profileID,
                accountID: accountID,
                coordinate: selection.coordinate,
                feedback: feedback
            ))
            try Task.checkCancellation()
            guard messageFeedbackOperation == operation,
                  profileID == operation.profileID,
                  accountID == operation.accountID,
                  conversation.id == operation.conversationID,
                  result.coordinate == selection.coordinate,
                  result.feedback == feedback else {
                throw MessageFeedbackError.unavailable
            }

            if let history = result.authoritativeHistory {
                guard Self.isExactAuthoritativeFeedbackHistory(
                    history,
                    coordinate: selection.coordinate,
                    expected: feedback
                ) else {
                    throw MessageFeedbackError.ambiguous(
                        RecoverableMessageFeedbackAmbiguity(
                            coordinate: selection.coordinate,
                            submittedFeedback: feedback,
                            authoritativeFeedback: nil,
                            reason: .verificationUnavailable
                        )
                    )
                }
                installMessages(history)
            } else {
                let matches = messages.indices.filter {
                    messages[$0].id == operation.messageID
                        && messages[$0].conversationID == operation.conversationID
                }
                guard matches.count == 1,
                      messages[matches[0]].feedback == operation.baselineFeedback else {
                    throw MessageFeedbackError.unavailable
                }
                messages[matches[0]].feedback = result.feedback
            }

            uncertainFeedbackTargets.remove(operation.messageID)
            historyState = .authoritative
            state = .loaded
            isShowingCache = false
            errorMessage = nil
            return result.resolution
        } catch is CancellationError {
            throw CancellationError()
        } catch let MessageFeedbackError.ambiguous(ambiguity) {
            uncertainFeedbackTargets.insert(operation.messageID)
            historyState = .notCurrent
            errorMessage = ambiguity.reason == .authoritativeMismatch
                ? "The saved feedback is not what you chose. Load the chat again to see it."
                : "It is not clear whether your feedback was saved. Load the chat again to check."
            throw MessageFeedbackError.ambiguous(ambiguity)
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
}
