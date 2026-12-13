import Foundation
import LibreChatDomain
import LibreChatProtocol

extension LibreChatRepository {
    func updateMessageFeedback(
        _ request: MessageFeedbackRequest
    ) async throws -> MessageFeedbackResult {
        try validateMessageFeedback(request)
        let apiRequest = try LibreChatMessagesAPI.updateFeedback(request)

        do {
            let response = try await runtime.restClient.send(apiRequest)
            let result = try response.domainModel(expected: request.coordinate)
            guard result.feedback == request.feedback else {
                throw MessageFeedbackError.ambiguous(
                    RecoverableMessageFeedbackAmbiguity(
                        coordinate: request.coordinate,
                        submittedFeedback: request.feedback,
                        authoritativeFeedback: result.feedback,
                        reason: .authoritativeMismatch
                    )
                )
            }
            await cacheConfirmedFeedback(result)
            return result
        } catch is CancellationError {
            // Cancellation can race a committed PUT. Never make the sheet's
            // next tap a blind repost of an outcome-unknown mutation.
            throw MessageFeedbackError.ambiguous(
                RecoverableMessageFeedbackAmbiguity(
                    coordinate: request.coordinate,
                    submittedFeedback: request.feedback,
                    authoritativeFeedback: nil,
                    reason: .verificationUnavailable
                )
            )
        } catch let error {
            if error.isUnauthorized { throw error }
            if error is MessageFeedbackError { throw error }
            guard Self.messageFeedbackRequiresReconciliation(error) else { throw error }
            return try await reconcileMessageFeedback(request)
        }
    }

    private func validateMessageFeedback(_ request: MessageFeedbackRequest) throws {
        guard request.profileID == profile.id else {
            throw MessageFeedbackError.profileMismatch
        }
        guard request.accountID == (try activeAccountID()) else {
            throw MessageFeedbackError.accountMismatch
        }
        let conversationID = request.coordinate.conversationID.rawValue
        let messageID = request.coordinate.messageID.rawValue
        guard !conversationID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !messageID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw MessageFeedbackError.blankIdentifier
        }
        guard !request.coordinate.conversationID.isLocalDraft,
              messageID != "new",
              !messageID.hasPrefix("local-") else {
            throw MessageFeedbackError.localIdentifier
        }
        if let text = request.feedback?.text,
           text.utf16.count > MessageFeedbackRequest.maximumTextUTF16Length {
            throw MessageFeedbackError.textTooLong(
                maximumUTF16Length: MessageFeedbackRequest.maximumTextUTF16Length
            )
        }
    }

    private func reconcileMessageFeedback(
        _ request: MessageFeedbackRequest
    ) async throws -> MessageFeedbackResult {
        let dtoHistory: [LibreChatMessageDTO]
        do {
            dtoHistory = try await runtime.restClient.send(APIRequest(
                path: "api/messages",
                pathComponents: ["api", "messages", request.coordinate.conversationID.rawValue],
                retryPolicy: .idempotent(maximumAttempts: 2)
            ))
        } catch is CancellationError {
            throw MessageFeedbackError.ambiguous(
                RecoverableMessageFeedbackAmbiguity(
                    coordinate: request.coordinate,
                    submittedFeedback: request.feedback,
                    authoritativeFeedback: nil,
                    reason: .verificationUnavailable
                )
            )
        } catch let error {
            if error.isUnauthorized { throw error }
            throw MessageFeedbackError.ambiguous(
                RecoverableMessageFeedbackAmbiguity(
                    coordinate: request.coordinate,
                    submittedFeedback: request.feedback,
                    authoritativeFeedback: nil,
                    reason: .verificationUnavailable
                )
            )
        }

        let matches = dtoHistory.filter {
            $0.messageID == request.coordinate.messageID.rawValue
        }
        guard matches.count == 1, let matchingDTO = matches.first else {
            throw MessageFeedbackError.ambiguous(
                RecoverableMessageFeedbackAmbiguity(
                    coordinate: request.coordinate,
                    submittedFeedback: request.feedback,
                    authoritativeFeedback: nil,
                    reason: .messageMissing
                )
            )
        }

        let authoritativeFeedback: MessageFeedback?
        do {
            authoritativeFeedback = try matchingDTO.feedback?.domainModel()
        } catch {
            throw MessageFeedbackError.ambiguous(
                RecoverableMessageFeedbackAmbiguity(
                    coordinate: request.coordinate,
                    submittedFeedback: request.feedback,
                    authoritativeFeedback: nil,
                    reason: .authoritativeMismatch
                )
            )
        }

        let history: [ChatMessage]
        do {
            history = try dtoHistory.map { dto in
                let message = try dto.domainModel(
                    defaultConversationID: request.coordinate.conversationID
                )
                guard message.conversationID == request.coordinate.conversationID else {
                    throw DTOMapperError.invalidField("message.conversationId")
                }
                return message
            }
            guard MessageTree(messages: history).isStructurallyValid else {
                throw DTOMapperError.invalidField("messages.parentMessageId")
            }
        } catch {
            throw MessageFeedbackError.ambiguous(
                RecoverableMessageFeedbackAmbiguity(
                    coordinate: request.coordinate,
                    submittedFeedback: request.feedback,
                    authoritativeFeedback: authoritativeFeedback,
                    reason: .verificationUnavailable
                )
            )
        }

        let accountID = try activeAccountID()
        try? await cache.save(
            messages: history,
            profileID: profile.id,
            accountID: accountID,
            conversationID: request.coordinate.conversationID
        )
        guard authoritativeFeedback == request.feedback else {
            throw MessageFeedbackError.ambiguous(
                RecoverableMessageFeedbackAmbiguity(
                    coordinate: request.coordinate,
                    submittedFeedback: request.feedback,
                    authoritativeFeedback: authoritativeFeedback,
                    reason: .authoritativeMismatch
                )
            )
        }
        return MessageFeedbackResult(
            coordinate: request.coordinate,
            feedback: authoritativeFeedback,
            resolution: .reconciledAfterAmbiguousFailure,
            authoritativeHistory: history
        )
    }

    private func cacheConfirmedFeedback(_ result: MessageFeedbackResult) async {
        guard let accountID,
              var history = try? await cache.messages(
                  profileID: profile.id,
                  accountID: accountID,
                  conversationID: result.coordinate.conversationID
              ),
              let index = history.firstIndex(where: {
                  $0.id == result.coordinate.messageID
                      && $0.conversationID == result.coordinate.conversationID
              }) else { return }
        history[index].feedback = result.feedback
        try? await cache.save(
            messages: history,
            profileID: profile.id,
            accountID: accountID,
            conversationID: result.coordinate.conversationID
        )
    }

    private static func messageFeedbackRequiresReconciliation(_ error: Error) -> Bool {
        if error is DTOMapperError { return true }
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
