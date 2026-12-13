import DesignKit
import Foundation
import LibreChatDomain
import LibreChatProtocol

extension ChatModel {
    var shareTargetMessageID: MessageID? {
        guard hasValidMessageTree,
              let tail = selectedBranchTail,
              !Self.isLocalMessageID(tail.id) else { return nil }
        return tail.id
    }

    var canShareSelectedBranch: Bool {
        !conversation.id.isLocalDraft
            && !isStreaming
            && messageEditOperation == nil
            && messageFeedbackOperation == nil
            && promptResubmitOperation == nil
            && responseRegenerationOperation == nil
            && conversationForkOperation == nil
            && historyState == .authoritative
            && shareTargetMessageID != nil
    }

    func conversationForkSelection(
        for messageID: MessageID
    ) -> ConversationForkSelection? {
        guard state == .loaded,
              !conversation.id.isLocalDraft,
              !isStreaming,
              activeGeneration == nil,
              messageEditOperation == nil,
              promptResubmitOperation == nil,
              responseRegenerationOperation == nil,
              steeringOperation == nil,
              conversationForkOperation == nil,
              routingState == .authoritative,
              historyState == .authoritative,
              hasValidMessageTree,
              let target = visibleMessages.first(where: { $0.id == messageID }),
              !Self.isLocalMessageID(target.id),
              !uncertainConversationForkTargets.contains(target.id),
              target.isUnfinished != true else { return nil }
        return ConversationForkSelection(
            profileID: profileID,
            accountID: accountID,
            sourceConversationID: conversation.id,
            targetMessage: target
        )
    }

    func forkConversation(
        _ selection: ConversationForkSelection
    ) async throws -> ConversationForkResult {
        guard conversationForkOperation == nil,
              let current = conversationForkSelection(for: selection.targetMessage.id),
              current == selection else {
            throw ConversationForkPresentationError.stale
        }
        let operation = ConversationForkOperationKey(
            id: UUID(),
            profileID: profileID,
            accountID: accountID,
            sourceConversationID: conversation.id,
            targetMessageID: selection.targetMessage.id
        )
        conversationForkOperation = operation
        defer {
            if conversationForkOperation == operation { conversationForkOperation = nil }
        }
        do {
            let result = try await repository.fork(ConversationForkRequest(
                profileID: profileID,
                accountID: accountID,
                conversationID: conversation.id,
                targetMessageID: selection.targetMessage.id,
                option: .directPath,
                splitAtTarget: false,
                latestMessageID: nil
            ))
            guard conversationForkOperation == operation,
                  profileID == operation.profileID,
                  accountID == operation.accountID,
                  conversation.id == operation.sourceConversationID,
                  result.conversation.id != conversation.id,
                  !result.messages.isEmpty else {
                throw ConversationForkPresentationError.invalidResult
            }
            return result
        } catch is CancellationError {
            throw ConversationForkPresentationError.preflightUnavailable
        } catch {
            let presentation = ConversationForkPresentationError.from(error)
            if presentation == .deliveryUncertain || presentation == .invalidResult {
                uncertainConversationForkTargets.insert(selection.targetMessage.id)
            }
            if error.isUnauthorized { await onUnauthorized() }
            throw presentation
        }
    }
}
