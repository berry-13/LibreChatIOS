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

struct MainAction {
    let title: String
    var identifier = "main-action"
    var hint = ""
    var isWorking = false
    var isReady = true
    let perform: () -> Void
}

/// A page to fill in, with one main action right below the fields. Where that
/// would be behind the keyboard or off the screen, it waits at the lower edge.
struct MainActionPage<Fields: View, More: View>: View {
    /// Nil for a page without one.
    let action: MainAction?
    let problem: String?
    @ViewBuilder let fields: Fields
    @ViewBuilder let more: More

    @State private var fieldsHeight: CGFloat = 0
    @State private var actionHeight: CGFloat = 0
    @State private var pageHeight: CGFloat = 0

    private var waitsAtTheEdge: Bool {
        pageHeight > 0 && fieldsHeight + actionHeight > pageHeight
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(spacing: 0) {
                    VStack(alignment: .leading, spacing: 14) {
                        fields
                        if let problem {
                            ProblemLabel(problem)
                                .font(.footnote)
                                .fixedSize(horizontal: false, vertical: true)
                                .id("problem")
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { fieldsHeight = $0 }
                    if !waitsAtTheEdge { button }
                    more
                }
                .modifier(Column())
                .padding(.bottom, 24)
            }
            .scrollDismissesKeyboard(.interactively)
            .onChange(of: problem) {
                // With the keyboard open it can come up out of sight.
                guard problem != nil else { return }
                withAnimation { proxy.scrollTo("problem", anchor: .bottom) }
            }
        }
        // Nothing that scrolls shows through behind the clock.
        .safeAreaInset(edge: .top, spacing: 0) {
            Color.clear.frame(height: 1)
                .background(Color(uiColor: .systemBackground), ignoresSafeAreaEdges: .top)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if waitsAtTheEdge {
                button
                    .modifier(Column())
                    .background(Color(uiColor: .systemBackground))
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { pageHeight = $0 }
        .background { AppBackground() }
    }

    @ViewBuilder private var button: some View {
        if let action {
            Button(action: action.perform) {
                Text(action.title)
                    .font(.body.weight(.semibold))
                    .frame(maxWidth: .infinity)
                    .overlay(alignment: .leading) {
                        if action.isWorking { ProgressView() }
                    }
            }
            .buttonStyle(.main)
            .controlSize(.large)
            .disabled(!action.isReady || action.isWorking)
            .accessibilityHint(action.hint)
            .accessibilityIdentifier(action.identifier)
            .padding(.vertical, 14)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { actionHeight = $0 }
        }
    }

    private struct Column: ViewModifier {
        func body(content: Content) -> some View {
            content
                .frame(maxWidth: 480)
                .padding(.horizontal, 20)
                .frame(maxWidth: .infinity)
        }
    }
}
