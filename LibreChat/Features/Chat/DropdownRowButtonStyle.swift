import DesignKit
import LibreChatDomain
import SwiftUI

/// Shared pressed-row highlight for dropdown rows: a quiet fill instead of
/// SwiftUI's default opacity flash.
struct DropdownRowButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(configuration.isPressed ? Color.primary.opacity(0.08) : Color.clear)
            )
            .animation(.smooth(duration: 0.12), value: configuration.isPressed)
    }
}
