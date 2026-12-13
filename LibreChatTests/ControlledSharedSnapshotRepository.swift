import LibreChatDomain
import LibreChatProtocol
import XCTest
@testable import LibreChat

actor ControlledSharedSnapshotRepository: SharedSnapshotRepository {
    private var requestCount = 0
    private var continuations: [Int: CheckedContinuation<SharedConversationSnapshot, Error>] = [:]

    func waitForRequestCount(_ expected: Int) async {
        while requestCount < expected {
            await Task.yield()
        }
    }

    func resolve(request: Int, title: String, revision: String) {
        continuations.removeValue(forKey: request)?.resume(returning: SharedConversationSnapshot(
            shareID: SharedLinkID(rawValue: "share"),
            conversationID: SharedConversationID(rawValue: "shared-\(request)"),
            title: title,
            revision: SharedSnapshotRevision(rawValue: revision),
            messages: []
        ))
    }

    func sharedSnapshot(for shareID: SharedLinkID) async throws -> SharedConversationSnapshot {
        requestCount += 1
        let currentRequest = requestCount
        return try await withCheckedThrowingContinuation { continuation in
            continuations[currentRequest] = continuation
        }
    }

    func forkSharedConversation(
        _ request: SharedConversationForkRequest
    ) throws -> SharedConversationForkResult {
        throw LibreChatProtocolError.invalidResponse
    }
}
