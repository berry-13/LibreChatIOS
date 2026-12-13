import LibreChatDomain
import LibreChatProtocol
import XCTest
@testable import LibreChat

final class AmbiguousStartRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var clientRequestIDs: [String] = []
    private var messageIDs: [String] = []

    var attemptCount: Int {
        lock.withLock { clientRequestIDs.count }
    }

    var uniqueClientRequestIDs: Set<String> {
        lock.withLock { Set(clientRequestIDs) }
    }

    var uniqueMessageIDs: Set<String> {
        lock.withLock { Set(messageIDs) }
    }

    func record(clientRequestID: String?, messageID: String?) {
        guard let clientRequestID, let messageID else { return }
        lock.withLock {
            clientRequestIDs.append(clientRequestID)
            messageIDs.append(messageID)
        }
    }

    func expectedConversationID() throws -> String {
        let requestID = try lock.withLock {
            try XCTUnwrap(clientRequestIDs.first)
        }
        return LibreChatGenerationIdentity.newConversationID(
            userID: "account",
            clientRequestID: requestID
        )
    }

    func messageID() throws -> String {
        try lock.withLock { try XCTUnwrap(messageIDs.first) }
    }
}
