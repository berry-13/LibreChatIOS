import LibreChatDomain
import LibreChatProtocol
import XCTest
@testable import LibreChat

actor SharedSnapshotRepositoryDouble: SharedSnapshotRepository {
    private var snapshotCalls = 0

    func snapshotCallCount() -> Int { snapshotCalls }

    func sharedSnapshot(for shareID: SharedLinkID) -> SharedConversationSnapshot {
        snapshotCalls += 1
        return SharedConversationSnapshot(
            shareID: shareID,
            conversationID: SharedConversationID(rawValue: "shared-conversation-\(snapshotCalls)"),
            title: "Published",
            revision: SharedSnapshotRevision(rawValue: "revision-\(snapshotCalls)"),
            messages: []
        )
    }

    func forkSharedConversation(
        _ request: SharedConversationForkRequest
    ) throws -> SharedConversationForkResult {
        throw LibreChatProtocolError.httpStatus(409, message: "Revision changed", retryAfter: nil)
    }
}
