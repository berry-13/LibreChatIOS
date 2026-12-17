import Foundation
import LibreChatDomain
import LibreChatProtocol

/// Only routing and instructions from a freshly validated catalog entry.
/// The comparison shares the primary turn's message and conversation.
struct AddedConversation: Encodable, Sendable {
    let endpoint: String
    let endpointType: String?
    let model: String?
    let agentID: String?
    let spec: String?
    let promptPrefix: String?
    let ephemeralAgent: GenerationEphemeralAgentRequest?

    init(_ target: ConversationTarget) {
        endpoint = target.endpoint
        endpointType = target.endpointType
        model = target.model
        agentID = target.agentID
        spec = target.spec
        promptPrefix = target.promptPrefix
        ephemeralAgent = target.ephemeralAgent.map { GenerationEphemeralAgentRequest($0) }
    }

    private enum CodingKeys: String, CodingKey {
        case endpoint, endpointType, model, spec, promptPrefix, ephemeralAgent
        case agentID = "agent_id"
    }
}

struct GenerationStartRequest: Encodable, Sendable {
    var addedConvo: AddedConversation? = nil
    let text: String
    let sender: String
    let clientTimestamp: String
    let isCreatedByUser: Bool
    let parentMessageID: String
    let conversationID: String
    let messageID: String
    let endpoint: String
    let endpointType: String?
    let model: String?
    let agentID: String?
    let assistantID: String?
    let spec: String?
    let promptPrefix: String?
    let ephemeralAgent: GenerationEphemeralAgentRequest?
    let isTemporary: Bool
    let isRegenerate: Bool
    let isContinued: Bool
    let clientRequestID: String
    let timezone: String
    let generationProtocolVersion: Int
    let files: [GenerationFileReference]
    let chatProjectID: String?
    let expectedPredecessorCreatedAt: Int64?
    let recoverySteerID: String?
    let overrideUserMessageID: String?
    let overrideParentMessageID: String?
    let responseMessageID: String?
    let manualSkills: [String]?
    let quotes: [String]?
    var reasoningOverride: ReasoningOverride?
    /// Manual compaction: the server runs the turn summarize-only.
    var compact: Bool? = nil
    /// The code approval mode this turn runs under; absent runs it under `ask`.
    var codeApprovalMode: String? = nil
    /// The chat's workspace decision: `attached` with its selections, or `without_attached`.
    var codeEnvironmentMode: String? = nil
    var codeWorkspaces: [CodeWorkspaceSelection]? = nil

    private enum CodingKeys: String, CodingKey {
        case addedConvo, text, sender, clientTimestamp, isCreatedByUser, endpoint, endpointType, model, spec, promptPrefix, ephemeralAgent
        case parentMessageID = "parentMessageId"
        case conversationID = "conversationId"
        case messageID = "messageId"
        case agentID = "agent_id"
        case assistantID = "assistant_id"
        case isTemporary, isRegenerate, isContinued
        case clientRequestID = "clientRequestId"
        case timezone, generationProtocolVersion, files, expectedPredecessorCreatedAt
        case recoverySteerID = "recoverySteerId"
        case overrideUserMessageID = "overrideUserMessageId"
        case overrideParentMessageID = "overrideParentMessageId"
        case responseMessageID = "responseMessageId"
        case manualSkills, quotes, reasoningOverride, compact, codeApprovalMode, codeEnvironmentMode, codeWorkspaces
        case chatProjectID = "chatProjectId"
    }
}
