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
            #if DEBUG
            .onScrollGeometryChange(for: [CGFloat].self) { place in
                [place.contentSize.height, place.contentOffset.y, place.visibleRect.maxY, place.containerSize.height, place.contentInsets.top, place.contentInsets.bottom]
                    .map { $0.rounded() }
            } action: { _, now in PreviewWay.log("list content/offset/visible/container/top/bottom \(now)") }
            #endif
        } else {
            content
        }
    }
}
