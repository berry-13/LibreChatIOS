import LibreChatDomain
import LibreChatProtocol
import XCTest
@testable import LibreChat

actor SharedLinkRepositoryDouble: SharedLinkRepository {
    private var lookups = 0
    private var createRequest: SharedLinkPublishRequest?

    func lookupCount() -> Int { lookups }
    func createdSnapshotFiles() -> Bool? { createRequest?.snapshotFiles }

    func sharedLink(for conversationID: ConversationID) -> SharedLinkState {
        lookups += 1
        return SharedLinkState(
            conversationID: conversationID,
            link: SharedLink(
                shareID: SharedLinkID(rawValue: "server-share"),
                resourceID: "resource",
                conversationID: conversationID,
                targetMessageID: MessageID(rawValue: "message")
            )
        )
    }

    func createSharedLink(
        for conversationID: ConversationID,
        request: SharedLinkPublishRequest
    ) throws -> SharedLinkMutationResult {
        createRequest = request
        throw LibreChatProtocolError.httpStatus(409, message: "Share already exists", retryAfter: nil)
    }

    func updateSharedLink(
        _ shareID: SharedLinkID,
        request: SharedLinkPublishRequest
    ) -> SharedLinkMutationResult {
        SharedLinkMutationResult(
            shareID: shareID,
            resourceID: "resource",
            conversationID: ConversationID(rawValue: "conversation"),
            targetMessageID: request.targetMessageID
        )
    }

    func deleteSharedLink(_ shareID: SharedLinkID) -> SharedLinkDeletionResult {
        SharedLinkDeletionResult(shareID: shareID, resourceID: "resource", message: "Deleted")
    }
}
