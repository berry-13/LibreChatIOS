import DesignKit
import LibreChatDomain
import SwiftUI
import UIKit

/// Neutral shimmering placeholder that holds the canvas brand slot while the
/// target's avatar loads (or before any target resolves).
struct BrandIconSkeleton: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var phase: CGFloat = -1

    var body: some View {
        RoundedRectangle(cornerRadius: 24, style: .continuous)
            .fill(Color.secondary.opacity(0.14))
            .frame(width: 96, height: 96)
            .overlay(
                GeometryReader { geometry in
                    LinearGradient(
                        colors: [.clear, Color.primary.opacity(0.10), .clear],
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                    .frame(width: geometry.size.width * 0.7)
                    .offset(x: reduceMotion ? 0 : phase * geometry.size.width * 1.6)
                }
                .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
            )
            .task(id: reduceMotion) {
                guard !reduceMotion else { return }
                withAnimation(.linear(duration: 1.1).repeatForever(autoreverses: false)) {
                    phase = 1
                }
            }
            .accessibilityHidden(true)
    }
}
