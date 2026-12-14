import Foundation
import LibreChatDomain
import LibreChatProtocol

extension LibreChatRepository {
    func enqueueQueuedTurn(_ request: QueuedTurnRequest) async throws -> QueuedTurnReceipt {
        _ = try activeAccountID()
        let response: HTTPResponse
        do {
            response = try await executeSteeringRequest(LibreChatQueuedTurnsAPI.enqueue(request), validatesStatus: false)
        } catch LibreChatProtocolError.unauthorized {
            throw LibreChatProtocolError.unauthorized
        } catch {
            // The POST may have reached the server; reconcile by request ID.
            throw QueuedTurnFailure.uncertain
        }
        return try LibreChatQueuedTurnsAPI.enqueued(from: response).receipt
    }

    func queuedTurns(conversationID: ConversationID, knownRequestIDs: [String]) async throws -> [QueuedTurnReceipt] {
        _ = try activeAccountID()
        let response = try await executeSteeringRequest(
            LibreChatQueuedTurnsAPI.list(conversationID: conversationID.rawValue, clientRequestIDs: knownRequestIDs),
            validatesStatus: false
        )
        return try LibreChatQueuedTurnsAPI.listed(from: response).receipts
    }

    func cancelQueuedTurn(id: String) async throws -> QueuedTurnReceipt {
        _ = try activeAccountID()
        let response = try await executeSteeringRequest(LibreChatQueuedTurnsAPI.cancel(queuedTurnID: id), validatesStatus: false)
        return try LibreChatQueuedTurnsAPI.cancelled(from: response)
    }

    /// The server-started run for an admitted turn, as recovery discovers a
    /// run this client did not start: the conversation's live job, matched
    /// to the turn's generation.
    func queuedTurnGeneration(conversationID: ConversationID, generationCreatedAt: Int64) async throws -> GenerationSnapshot? {
        let accountID = try activeAccountID()
        let status = try await generationStatus(
            conversationID: conversationID,
            protocolVersion: Self.generationProtocolVersion
        )
        guard let streamID = status.streamID,
              status.createdAt == generationCreatedAt,
              status.generationProtocolVersion == Self.generationProtocolVersion else { return nil }
        let handle = latestSnapshots.keys.first {
            $0.conversationID == conversationID
                && $0.streamID == streamID
                && $0.generationCreatedAt == generationCreatedAt
        } ?? GenerationHandle(
            profileID: profile.id,
            accountID: accountID,
            clientRequestID: UUID(),
            streamID: streamID,
            conversationID: conversationID,
            generationCreatedAt: generationCreatedAt,
            protocolVersion: Self.generationProtocolVersion
        )
        return try await reconcile(handle, with: status)
    }
}
