import DesignKit
import LibreChatDomain
import SwiftUI

struct ChatScrollInteractionModifier: ViewModifier {
    let began: () -> Void
    let ended: () -> Void
    @State private var fallbackInteractionIsActive = false

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 18.0, *) {
            dragAware(content)
                .onScrollPhaseChange { _, phase in
                    switch phase {
                    case .tracking, .interacting, .decelerating:
                        beginInteractionIfNeeded()
                    case .idle:
                        endInteractionIfNeeded()
                    case .animating:
                        break
                    @unknown default:
                        break
                    }
                }
        } else {
            dragAware(content)
        }
    }

    private func dragAware(_ content: Content) -> some View {
        content.simultaneousGesture(
            DragGesture(minimumDistance: 1)
                .onChanged { _ in beginInteractionIfNeeded() }
                .onEnded { _ in endInteractionIfNeeded() }
        )
    }

    private func beginInteractionIfNeeded() {
        guard !fallbackInteractionIsActive else { return }
        fallbackInteractionIsActive = true
        began()
    }

    private func endInteractionIfNeeded() {
        guard fallbackInteractionIsActive else { return }
        fallbackInteractionIsActive = false
        ended()
    }
}
