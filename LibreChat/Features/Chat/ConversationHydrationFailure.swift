import DesignKit
import Foundation
import LibreChatDomain
import LibreChatProtocol

enum ConversationHydrationFailure: LocalizedError {
    case invalidAuthoritativeConversation

    var errorDescription: String? {
        "LibreChat did not return a complete conversation target."
    }
}
