import LibreChatDomain
import LibreChatProtocol
import XCTest
@testable import LibreChat

actor SharedLinkFailureRepositoryDouble: SharedLinkRepository {
    enum Mode: Equatable, Sendable {
        case expiredOnUpdate
        case deniedOnCreate
    }

    private let mode: Mode

    init(mode: Mode) {
        self.mode = mode
    }

    func sharedLink(for conversationID: ConversationID) -> SharedLinkState {
        SharedLinkState(
            conversationID: conversationID,
            link: SharedLink(
                shareID: SharedLinkID(rawValue: "share"),
                conversationID: conversationID
            )
        )
    }

    func createSharedLink(
        for conversationID: ConversationID,
        request: SharedLinkPublishRequest
    ) throws -> SharedLinkMutationResult {
        if mode == .deniedOnCreate {
            throw LibreChatProtocolError.httpStatus(403, message: "Forbidden", retryAfter: nil)
        }
        return SharedLinkMutationResult(
            shareID: SharedLinkID(rawValue: "share"),
            conversationID: conversationID
        )
    }

    func updateSharedLink(
        _ shareID: SharedLinkID,
        request: SharedLinkPublishRequest
    ) throws -> SharedLinkMutationResult {
        if mode == .expiredOnUpdate {
            throw LibreChatProtocolError.httpStatus(404, message: "Share not found", retryAfter: nil)
        }
        return SharedLinkMutationResult(
            shareID: shareID,
            conversationID: ConversationID(rawValue: "conversation")
        )
    }

    func deleteSharedLink(_ shareID: SharedLinkID) -> SharedLinkDeletionResult {
        SharedLinkDeletionResult(shareID: shareID, message: "Deleted")
    }
}
