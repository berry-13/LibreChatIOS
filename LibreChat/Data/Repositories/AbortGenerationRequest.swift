import Foundation
import LibreChatDomain
import LibreChatProtocol

struct AbortGenerationRequest: Encodable, Sendable {
    let streamID: String
    let conversationID: String
    let generationCreatedAt: Int64?
    let generationProtocolVersion: Int

    private enum CodingKeys: String, CodingKey {
        case streamID = "streamId"
        case conversationID = "conversationId"
        case generationCreatedAt, generationProtocolVersion
    }
}
