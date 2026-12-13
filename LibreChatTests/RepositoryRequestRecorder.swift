import LibreChatDomain
import LibreChatProtocol
import XCTest
@testable import LibreChat

final class RepositoryRequestRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var clientRequestIDs: [String] = []
    private var messageIDs: [String] = []
    private var overrideParentMessageIDs: [String] = []
    private var responseMessageIDs: [String] = []

    var count: Int {
        lock.withLock { clientRequestIDs.count }
    }

    var uniqueClientRequestIDs: Set<String> {
        lock.withLock { Set(clientRequestIDs) }
    }

    var uniqueMessageIDs: Set<String> {
        lock.withLock { Set(messageIDs) }
    }

    var uniqueOverrideParentMessageIDs: Set<String> {
        lock.withLock { Set(overrideParentMessageIDs) }
    }

    var uniqueResponseMessageIDs: Set<String> {
        lock.withLock { Set(responseMessageIDs) }
    }

    func record(clientRequestID: String?) {
        guard let clientRequestID else { return }
        lock.withLock { clientRequestIDs.append(clientRequestID) }
    }

    func record(
        clientRequestID: String?,
        messageID: String?,
        overrideParentMessageID: String?,
        responseMessageID: String?
    ) {
        guard let clientRequestID,
              let messageID,
              let overrideParentMessageID,
              let responseMessageID else { return }
        lock.withLock {
            clientRequestIDs.append(clientRequestID)
            messageIDs.append(messageID)
            overrideParentMessageIDs.append(overrideParentMessageID)
            responseMessageIDs.append(responseMessageID)
        }
    }
}
