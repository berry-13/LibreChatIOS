import DesignKit
import Foundation
import LibreChatDomain
import LibreChatProtocol

enum ConversationHydrationFailure: LocalizedError {
    case invalidAuthoritativeConversation

    var errorDescription: String? {
        "The server did not say which model this chat uses."
    }
}
