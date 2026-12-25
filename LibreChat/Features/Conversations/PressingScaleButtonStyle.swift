import LibreChatDomain
import SwiftUI

/// Quiet press feedback shared by floating controls: a small scale dip
/// instead of SwiftUI's default opacity flash, disabled under Reduce Motion.
struct PressingScaleButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.modifier(PressingScale(isPressed: configuration.isPressed))
    }
}

/// A modifier, so every style that uses it can read Reduce Motion. A style
/// made inside another one has no environment, and each try is logged.
private struct PressingScale: ViewModifier {
    let isPressed: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .scaleEffect(isPressed && !reduceMotion ? 0.94 : 1)
            .animation(reduceMotion ? nil : .smooth(duration: 0.16), value: isPressed)
    }
}

/// Small grey controls that belong to a text above or beside them, such as the
/// actions under a reply: the same press feedback, with a full-size touch area.
struct QuietActionButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .modifier(PressingScale(isPressed: configuration.isPressed))
            .foregroundStyle(.secondary)
            .opacity(isEnabled ? 1 : 0.4)
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(Rectangle())
    }
}
