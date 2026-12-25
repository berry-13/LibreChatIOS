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

/// Small grey controls that belong to a text above or beside them, such as the
/// actions under a reply: the same press feedback, with a full-size touch area.
struct QuietActionButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        PressingScaleButtonStyle().makeBody(configuration: configuration)
            .foregroundStyle(.secondary)
            .opacity(isEnabled ? 1 : 0.4)
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(Rectangle())
    }
}
