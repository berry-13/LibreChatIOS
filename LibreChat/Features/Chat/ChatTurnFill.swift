import Observation
import SwiftUI

/// Gives the newest reply enough room that the message above it rests at the
/// top of the screen, so a reply is read from its first line while the rest
/// arrives below. Kept off `ChatView`, whose body must not run per frame.
@MainActor
@Observable
final class ChatTurnFill {
    /// Set once something is sent here; opened history keeps its natural end.
    var isActive = false
    var viewportHeight: CGFloat = 0
    var promptHeight: CGFloat = 0

    /// Row spacing, list padding and the end marker below the reply.
    private static let surroundings: CGFloat = 97

    var replyHeight: CGFloat? {
        guard Trial.list != "natural", isActive, viewportHeight > 0 else { return nil }
        // A long message may not push its own reply off the screen.
        let prompt = min(promptHeight, viewportHeight * 0.4)
        return max(0, viewportHeight - prompt - Self.surroundings)
    }
}

struct ChatTurnRow: ViewModifier {
    enum Role: Equatable {
        case prompt, reply, other
    }

    let role: Role
    let fill: ChatTurnFill
    @State private var measured = Measured()

    /// Not observed: a height that is only remembered draws nothing new.
    private final class Measured {
        var height: CGFloat = 0
    }

    func body(content: Content) -> some View {
        let _ = Trial.log("row \(role) drawn")
        content
            .frame(minHeight: role == .reply ? fill.replyHeight : nil, alignment: .top)
            .onGeometryChange(for: CGFloat.self) { proxy in
                proxy.size.height
            } action: { height in
                Trial.log("row \(role) height \(height)")
                if role != .reply { measured.height = height }
                if role == .prompt { fill.promptHeight = height }
            }
            .onAppear { Trial.log("row \(role) comes") }
            .onDisappear { Trial.log("row \(role) goes") }
            .onChange(of: role) { _, role in
                // A queued message arrives before its reply, so it was already
                // measured when it becomes the prompt.
                if role == .prompt { fill.promptHeight = measured.height }
            }
    }
}
