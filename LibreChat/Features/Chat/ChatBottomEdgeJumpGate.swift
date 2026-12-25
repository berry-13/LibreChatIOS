import DesignKit
import LibreChatDomain
import SwiftUI

struct ChatBottomEdgeJumpGate: ViewModifier {
    let token: Int
    var animates = false

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 18.0, *) {
            content.modifier(ChatBottomEdgeJumpModifier(token: token, animates: animates))
        } else {
            content
        }
    }
}
