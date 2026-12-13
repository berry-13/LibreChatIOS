import Foundation
import LibreChatDomain
import LibreChatProtocol

struct DeleteConversationEnvelope: Encodable, Sendable {
    let arg: DeleteConversationRequest
}
