import Foundation
import LibreChatDomain
import LibreChatProtocol

struct PendingInteractionResponse: Encodable, Sendable {
    let conversationID: String
    let generationCreatedAt: Int64
    let generationProtocolVersion: Int
    let actionID: String
    let endpoint: String
    let agentID: String?
    let decisions: [ToolApprovalResolutionPayload]?
    let answer: String?
    let answers: [String: String]?

    private enum CodingKeys: String, CodingKey {
        case conversationID = "conversationId"
        case generationCreatedAt, generationProtocolVersion
        case actionID = "actionId"
        case endpoint, decisions, answer, answers
        case agentID = "agent_id"
    }
}
