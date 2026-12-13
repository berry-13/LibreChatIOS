import DesignKit
import LibreChatDomain
import SwiftUI
import UIKit

struct ChatScrollGeometryModifier: ViewModifier {
    let changed: (CGFloat) -> Void

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 18.0, *) {
            content.onScrollGeometryChange(for: CGFloat.self) { geometry in
                max(0, geometry.contentSize.height - geometry.visibleRect.maxY)
            } action: { _, distanceFromBottom in
                changed(distanceFromBottom)
            }
        } else {
            content
        }
    }
}
