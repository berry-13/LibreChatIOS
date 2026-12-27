import DesignKit
import LibreChatDomain
import SwiftUI

enum ChatScrollAnchor {
    /// What stands under the last message while the server works or asks.
    static let activity = "chat-activity"
    /// The place in a message that search found.
    static let found = "chat-found"
    static let coordinateSpace = "chat-scroll-space"
}
