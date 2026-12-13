import DesignKit
import LibreChatDomain
import SwiftUI

/// Quiet press feedback for the send control: a small scale dip instead of
/// SwiftUI's default opacity flash.
struct SendButtonStyle: ButtonStyle {
    let reduceMotion: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(
                configuration.isPressed && !reduceMotion ? 0.88 : 1
            )
            .animation(
                reduceMotion ? nil : .smooth(duration: 0.16),
                value: configuration.isPressed
            )
    }
}
