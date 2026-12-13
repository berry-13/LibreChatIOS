import DesignKit
import LibreChatDomain
import SwiftUI
import UIKit

/// The composer's send/stop control. One 36pt circle that fills with the
/// theme's primary color the moment it becomes usable, swaps its symbol with
/// a gentle transition, and presses with a small scale, monochrome in both
/// appearances like ChatGPT's composer action.
struct SendButton: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let isStreaming: Bool
    let isStopping: Bool
    let isActive: Bool
    let isBlocked: Bool
    let send: @MainActor () -> Void
    let stop: @MainActor () -> Void

    private var isEnabled: Bool {
        !isStopping && !isBlocked && (isStreaming || isActive)
    }

    var body: some View {
        Button(action: handleTap) {
            ZStack {
                Circle()
                    .fill(fillColor)
                symbol
                    .font(.system(size: 16, weight: .bold))
                    .foregroundStyle(symbolColor)
                    .contentTransition(.symbolEffect(.replace))
            }
            .frame(width: 36, height: 36)
            .shadow(
                color: .black.opacity(isEnabled ? 0.18 : 0),
                radius: isEnabled ? 5 : 0,
                y: 2
            )
            .frame(width: 40, height: 40)
            .contentShape(Circle())
        }
        .buttonStyle(SendButtonStyle(reduceMotion: reduceMotion))
        .animation(.smooth(duration: 0.2), value: isEnabled)
        .animation(.smooth(duration: 0.2), value: isStreaming)
    }

    private func handleTap() {
        isStreaming ? stop() : send()
    }

    private var fillColor: Color {
        isEnabled ? .primary : Color.secondary.opacity(0.28)
    }

    // The idle state must stay legible on the glass composer: a subdued but
    // clearly readable primary-tinted glyph instead of secondary-on-gray.
    private var symbolColor: Color {
        isEnabled ? Color(uiColor: .systemBackground) : Color.primary.opacity(0.55)
    }

    @ViewBuilder
    private var symbol: some View {
        if isStopping {
            Image(systemName: "hourglass")
                .symbolEffect(.pulse, isActive: !reduceMotion)
        } else if isStreaming {
            Image(systemName: "stop.fill")
        } else {
            Image(systemName: "arrow.up")
        }
    }
}
