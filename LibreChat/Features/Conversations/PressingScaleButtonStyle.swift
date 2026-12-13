import LibreChatDomain
import SwiftUI

/// Quiet press feedback shared by floating controls: a small scale dip
/// instead of SwiftUI's default opacity flash, disabled under Reduce Motion.
struct PressingScaleButtonStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.94 : 1)
            .animation(reduceMotion ? nil : .smooth(duration: 0.16), value: configuration.isPressed)
    }
}
