import DesignKit
import LibreChatDomain
import SwiftUI

/// iOS 18+ bottom jumps request the scroll view's bottom edge through a
/// `ScrollPosition`, which positions from the lazy list's estimates instead of
/// resolving a row identity (a `ScrollViewReader` marker scroll would
/// materialize every row between the viewport and the marker). Bumping `token`
/// requests a jump; the position state lives inside the modifier so call sites
/// don't need the iOS 18 type. iOS 17 keeps the marker fallback.
/// Preview only: which way of following the keyboard this run films.
enum JumpTrial {
    static let way = ProcessInfo.processInfo.environment["PREVIEW_JUMP"] ?? "base"
}

@available(iOS 18.0, *)
struct ChatBottomEdgeJumpModifier: ViewModifier {
    let token: Int
    var animates = false
    @State private var position = ScrollPosition()

    func body(content: Content) -> some View {
        content
            .scrollPosition($position)
            .onChange(of: token) {
                let trial: Animation? = JumpTrial.way.hasPrefix("spring")
                    ? .interpolatingSpring(mass: 3, stiffness: 1000, damping: 500) : nil
                withAnimation(animates ? .smooth(duration: 0.35) : trial) {
                    position.scrollTo(edge: .bottom)
                }
            }
    }
}
