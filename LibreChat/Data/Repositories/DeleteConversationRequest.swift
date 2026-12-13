import Foundation
import LibreChatDomain
import LibreChatProtocol

struct DeleteConversationRequest: Encodable, Sendable {
    let conversationID: String

    private enum CodingKeys: String, CodingKey {
        case conversationID = "conversationId"
    }
}
