import LibreChatDomain
import LibreChatProtocol
import XCTest
@testable import LibreChat

actor SharedSnapshotFailureRepository: SharedSnapshotRepository {
    enum Mode: Sendable, Equatable {
        case missingRevision
        case transport
        case forbidden
        case expired
    }

    private let mode: Mode
    private var forkCalls = 0

    init(mode: Mode) {
        self.mode = mode
    }

    func forkCallCount() -> Int { forkCalls }

    func sharedSnapshot(for shareID: SharedLinkID) -> SharedConversationSnapshot {
        SharedConversationSnapshot(
            shareID: shareID,
            conversationID: SharedConversationID(rawValue: "shared-conversation"),
            title: "Published",
            revision: mode == .missingRevision ? nil : SharedSnapshotRevision(rawValue: "revision"),
            messages: []
        )
    }

    func forkSharedConversation(
        _ request: SharedConversationForkRequest
    ) throws -> SharedConversationForkResult {
        forkCalls += 1
        switch mode {
        case .missingRevision:
            throw LibreChatProtocolError.invalidResponse
        case .transport:
            throw LibreChatProtocolError.transport("Connection lost")
        case .forbidden:
            throw LibreChatProtocolError.httpStatus(403, message: "Forbidden", retryAfter: nil)
        case .expired:
            throw LibreChatProtocolError.httpStatus(404, message: "Not found", retryAfter: nil)
        }
    }
}
