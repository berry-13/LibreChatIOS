import SwiftUI

/// The LibreChat mark in the middle of the screen, exactly where the system
/// launch screen shows it, with optional details below. Details never move the
/// mark, unless the screen is too low for both.
struct LaunchMark<Details: View>: View {
    /// Off beside a chat list, where the middle is that of the free part.
    var fillsScreen = true
    @ViewBuilder let details: Details

    var body: some View {
        ViewThatFits(in: .vertical) {
            VStack(spacing: 22) {
                details.hidden().accessibilityHidden(true)
                mark
                details
            }
            VStack(spacing: 22) {
                mark
                details
            }
        }
        .padding(.horizontal, 32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .ignoresSafeArea(edges: fillsScreen ? .all : [])
    }

    private var mark: some View {
        Image("LaunchMark").accessibilityHidden(true)
    }
}

/// Covers the app from the launch screen until its first screen can be used.
struct LaunchLoadingView: View {
    var body: some View {
        LaunchMark { LaunchDot() }
            .background(AppBackground())
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Loading")
    }
}

/// One breathing dot, only for a wait long enough to wonder about. Still under
/// Reduce Motion.
struct LaunchDot: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isPulsing = false

    var body: some View {
        Circle()
            .fill(Color.secondary)
            .frame(width: 8, height: 8)
            .scaleEffect(isPulsing ? 0.6 : 1)
            .opacity(isPulsing ? 0.35 : 1)
            .onAppear {
                guard !reduceMotion else { return }
                withAnimation(.easeInOut(duration: 0.85).repeatForever(autoreverses: true)) {
                    isPulsing = true
                }
            }
            .appearsLate()
    }
}

extension View {
    /// Keeps a waiting sign away when the wait is over at once, so it does not flash.
    func appearsLate() -> some View { modifier(LateAppearance()) }
}

private struct LateAppearance: ViewModifier {
    @State private var isShown = false

    func body(content: Content) -> some View {
        content
            .opacity(isShown ? 1 : 0)
            .task {
                try? await Task.sleep(for: .milliseconds(400))
                guard !Task.isCancelled else { return }
                withAnimation(.easeIn(duration: 0.2)) { isShown = true }
            }
    }
}
