import SwiftUI

/// The one filled button for the main action of a screen: `.buttonStyle(.main)`.
///
/// The accent colour is nearly white in dark mode, where the system style
/// would still write white on it. So fill and text are only set here, as a pair.
struct MainButtonStyle: PrimitiveButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        MainButton(configuration: configuration)
    }
}

extension PrimitiveButtonStyle where Self == MainButtonStyle {
    static var main: MainButtonStyle { MainButtonStyle() }
}

private struct MainButton: View {
    @Environment(\.isEnabled) private var isEnabled
    let configuration: PrimitiveButtonStyleConfiguration

    var body: some View {
        Button(action: configuration.trigger) {
            configuration.label
                .foregroundStyle(Color(uiColor: isEnabled ? .systemBackground : .secondaryLabel))
        }
        .buttonStyle(.borderedProminent)
        .tint(.accentColor)
    }
}
