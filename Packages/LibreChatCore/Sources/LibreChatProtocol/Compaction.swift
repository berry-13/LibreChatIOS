import Foundation
import LibreChatDomain

/// `POST /api/agents/chat/compact`: asks the running response to compact its
/// context at its next model boundary. An idle chat is compacted with a
/// summarize-only turn instead (`ChatRequestAction.compact`).
public enum LibreChatCompactionAPI {
    /// 202 when queued; 409 `RUN_REPLACED` or `COMPACTION_NOT_AVAILABLE`,
    /// 404 `NO_ACTIVE_RUN` when the response has already moved on.
    public static func queue(
        conversationID: ConversationID,
        generationCreatedAt: Int64
    ) throws -> APIRequest<CompactionQueuedDTO> {
        try APIRequest(
            method: .post,
            path: "api/agents/chat/compact",
            body: CompactionTargetDTO(conversationId: conversationID.rawValue, generationCreatedAt: generationCreatedAt),
            // Queuing twice for the same run is harmless; the server keeps one.
            retryPolicy: .idempotent(maximumAttempts: 2)
        )
    }
}

struct CompactionTargetDTO: Encodable, Sendable {
    let conversationId: String
    let generationCreatedAt: Int64
}

public struct CompactionQueuedDTO: Decodable, Equatable, Sendable {
    public let queued: Bool?
}
