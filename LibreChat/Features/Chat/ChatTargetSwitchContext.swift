import DesignKit
import LibreChatDomain
import SwiftUI

struct ChatTargetSwitchContext: Identifiable, Hashable {
    let conversation: LibreChatDomain.Conversation

    var id: ConversationID { conversation.id }
}
