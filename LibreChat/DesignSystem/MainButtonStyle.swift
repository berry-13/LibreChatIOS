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

/// The main action of a screen with typing. It stands below the part that
/// scrolls and rises with the keyboard, so it is never behind it.
struct MainActionBar: View {
    let title: String
    var isWorking = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            MainActionLabel(title: title, isWorking: isWorking)
        }
        .buttonStyle(.main)
        .controlSize(.large)
        .disabled(isWorking)
        .frame(maxWidth: 472)
        .padding(.horizontal, 24)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity)
        .background(.bar)
    }
}

private struct MainActionLabel: View {
    let title: String
    let isWorking: Bool

    var body: some View {
        Text(title)
            .font(.body.weight(.semibold))
            .frame(maxWidth: .infinity)
            .overlay(alignment: .leading) {
                if isWorking { ProgressView() }
            }
    }
}

extension View {
    /// For a scroll view with a `ProblemLabel` that has the id "problem". With the
    /// keyboard open or in large text it would come up out of sight.
    func scrollsToProblem(_ problem: String?) -> some View {
        ScrollViewReader { proxy in
            onChange(of: problem) {
                guard problem != nil else { return }
                withAnimation { proxy.scrollTo("problem", anchor: .bottom) }
            }
        }
    }
}
