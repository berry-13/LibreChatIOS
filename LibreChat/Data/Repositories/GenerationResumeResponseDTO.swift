import Foundation
import LibreChatDomain
import LibreChatProtocol

struct GenerationResumeResponseDTO: Decodable, Sendable {
    let streamID: String?
    let conversationID: String?
    let status: String?
    let generationProtocolVersion: Int?

    private enum CodingKeys: String, CodingKey {
        case streamID = "streamId"
        case conversationID = "conversationId"
        case status, generationProtocolVersion
    }
}
