import LibreChatDomain
import SwiftUI

/// The chat of one window and the place in it, so that both are there again
/// after iOS has closed the app. Only names, never any text.
struct ReadingPlace: Codable, Equatable {
    let server: ServerProfileID
    let account: AccountID
    let conversation: ConversationID
    /// Nil at the end of the chat.
    var message: MessageID?
    /// What was above the screen, from the top of that message.
    var offset: CGFloat = 0
}

/// What stands at the top of the screen now. Not observed: it changes while
/// scrolling and draws nothing.
@MainActor
final class ReadingSpot {
    var message: MessageID?
    var offset: CGFloat = 0
    var isAtTheEnd = true
    /// The chat still goes to the place saved before, so that one counts.
    var isOnTheWay = false
}

extension EnvironmentValues {
    @Entry var readingSpot: ReadingSpot?
}

extension View {
    /// Only the message that crosses the top edge answers, and only every few
    /// points.
    func remembersReading(of message: MessageID, in spot: ReadingSpot?) -> some View {
        onGeometryChange(for: CGFloat?.self) { place in
            guard let chat = place.bounds(of: .scrollView),
                  (0 ..< max(place.size.height, 1)).contains(chat.minY) else { return nil }
            return (chat.minY / 8).rounded(.down) * 8
        } action: { offset in
            guard let offset else { return }
            spot?.message = message
            spot?.offset = offset
        }
    }
}
