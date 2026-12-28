import DesignKit
import LibreChatDomain
import SwiftUI

enum ChatScrollAnchor {
    /// The last messages, with what the server is doing below them.
    static let end = "chat-end"
    /// The place in a message that search found.
    static let found = "chat-found"
    /// Where someone moved the page to while the chat was still opening.
    static let kept = "chat-kept"
    static let coordinateSpace = "chat-scroll-space"
}
