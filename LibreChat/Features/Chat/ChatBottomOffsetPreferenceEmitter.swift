import DesignKit
import LibreChatDomain
import SwiftUI

/// Emits the bottom-marker offset for the iOS 17 follow fallback only. On
/// iOS 18+ the distance-from-bottom comes from `onScrollGeometryChange`, and
/// skipping the per-layout preference emission keeps scroll frames free of
/// preference reduction work.
struct ChatBottomOffsetPreferenceEmitter: ViewModifier {
    @ViewBuilder
    func body(content: Content) -> some View {
        if #unavailable(iOS 18.0) {
            content.background {
                GeometryReader { geometry in
                    Color.clear.preference(
                        key: ChatBottomOffsetPreferenceKey.self,
                        value: geometry.frame(in: .named(ChatScrollAnchor.coordinateSpace)).maxY
                    )
                }
            }
        } else {
            content
        }
    }
}
