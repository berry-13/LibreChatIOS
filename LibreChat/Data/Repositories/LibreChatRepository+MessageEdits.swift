import Foundation
import LibreChatDomain
import LibreChatProtocol

extension LibreChatRepository {
    func branchResponse(_ source: ChatMessage, agentID: String, accountID: AccountID) async throws -> MessageID {
        guard try activeAccountID() == accountID else { throw MessageEditError.accountMismatch }
        guard !source.conversationID.isLocalDraft, source.responseAgents.values.contains(agentID),
              case .assistant = source.author else { throw DTOMapperError.invalidField("agentId") }
        let request = try LibreChatMessagesAPI.branch(messageID: source.id, agentID: agentID)
        let saved = try await runtime.restClient.send(request).domainModel()
        guard try activeAccountID() == accountID,
              saved.id != source.id, saved.conversationID == source.conversationID,
              saved.parentMessageID == source.parentMessageID,
              case .assistant = saved.author else { throw DTOMapperError.invalidField("branch") }
        return saved.id
    }

    func saveMessageEdit(_ edit: MessageEditRequest) async throws -> MessageEditResult {
        try validateMessageEdit(edit)
        let request = try LibreChatMessagesAPI.update(
            coordinate: edit.coordinate,
            text: edit.text
        )

        do {
            _ = try await runtime.restClient.send(request)
            return try await reconcileMessageEdit(
                edit,
                resolution: .confirmedAfterResponse
            )
        } catch is CancellationError {
            throw CancellationError()
        } catch let error {
            if error.isUnauthorized { throw error }
            guard Self.messageEditRequiresReconciliation(error) else { throw error }
            return try await reconcileMessageEdit(
                edit,
                resolution: .reconciledAfterAmbiguousFailure
            )
        }
    }

    private func validateMessageEdit(_ edit: MessageEditRequest) throws {
        guard edit.profileID == profile.id else { throw MessageEditError.profileMismatch }
        guard edit.accountID == (try activeAccountID()) else { throw MessageEditError.accountMismatch }

        let conversationID = edit.coordinate.conversationID.rawValue
        let messageID = edit.coordinate.messageID.rawValue
        guard !conversationID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !messageID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw MessageEditError.blankIdentifier
        }
        guard !edit.coordinate.conversationID.isLocalDraft,
              messageID != "new",
              !messageID.hasPrefix("local-") else {
            throw MessageEditError.localIdentifier
        }
        guard !edit.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw MessageEditError.blankText
        }
        guard edit.text.utf16.count <= MessageEditRequest.maximumTextUTF16Length else {
            throw MessageEditError.textTooLong(
                maximumUTF16Length: MessageEditRequest.maximumTextUTF16Length
            )
        }
        if case let .contentPart(index, _) = edit.coordinate.location, index < 0 {
            throw MessageEditError.negativeContentPartIndex
        }
    }

    private func reconcileMessageEdit(
        _ edit: MessageEditRequest,
        resolution: MessageEditResolution
    ) async throws -> MessageEditResult {
        let history: [ChatMessage]
        do {
            history = try await messages(conversationID: edit.coordinate.conversationID)
        } catch is CancellationError {
            throw CancellationError()
        } catch let error {
            if error.isUnauthorized { throw error }
            throw MessageEditError.ambiguous(RecoverableMessageEditAmbiguity(
                coordinate: edit.coordinate,
                submittedText: edit.text,
                authoritativeText: nil,
                reason: .verificationUnavailable
            ))
        }

        let authoritativeText = history
            .first(where: {
                $0.id == edit.coordinate.messageID
                    && $0.conversationID == edit.coordinate.conversationID
            })?
            .editableTextCatalog
            .first(where: { $0.location == edit.coordinate.location })?
            .text
        guard authoritativeText == edit.text else {
            throw MessageEditError.ambiguous(RecoverableMessageEditAmbiguity(
                coordinate: edit.coordinate,
                submittedText: edit.text,
                authoritativeText: authoritativeText,
                reason: .authoritativeMismatch
            ))
        }
        return MessageEditResult(
            coordinate: edit.coordinate,
            resolution: resolution,
            authoritativeHistory: history
        )
    }

    private static func messageEditRequiresReconciliation(_ error: Error) -> Bool {
        guard let error = error as? LibreChatProtocolError else { return false }
        return switch error {
        case .transport, .invalidResponse, .decoding, .serverNotReady:
            true
        case let .httpStatus(status, _, _):
            status >= 500
        default:
            false
        }
    }
}
