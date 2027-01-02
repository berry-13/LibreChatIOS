import DesignKit
import LibreChatDomain
import SwiftUI

struct ChatBottomEdgeJumpGate: ViewModifier {
    let token: Int
    let animation: () -> Animation?

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 18.0, *) {
            content.modifier(ChatBottomEdgeJumpModifier(token: token, animation: animation))
        } else {
            content
        }
    }
}
