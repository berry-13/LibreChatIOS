import SwiftUI
import UIKit

/// Copies text and shows for two seconds that it did. Every copy button in the
/// app is this one, so they share the icon, the words and the movement; the
/// place it sits in only decides the font, the colour and the button style.
struct CopyButton: View {
    private let title: String
    private let copiedTitle: String
    private let spokenTitle: String?
    private let text: () -> String
    private let onCopy: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var copiedAt: Date?

    /// - Parameters:
    ///   - copiedTitle: Shown while `title` is replaced. A value that is its own
    ///     title, such as an identifier, stays on screen.
    ///   - spokenTitle: What VoiceOver calls it when the title alone does not
    ///     say what is copied.
    ///   - text: Only put together by the tap.
    init(
        title: String, copiedTitle: String = "Copied", spokenTitle: String? = nil,
        text: @autoclosure @escaping () -> String, onCopy: @escaping () -> Void = {}
    ) {
        self.title = title
        self.copiedTitle = copiedTitle
        self.spokenTitle = spokenTitle
        self.text = text
        self.onCopy = onCopy
    }

    var body: some View {
        let isCopied = copiedAt != nil
        Button {
            UIPasteboard.general.string = text()
            showCopied()
            UIAccessibility.post(notification: .announcement, argument: "Copied")
            onCopy()
        } label: {
            Label(isCopied ? copiedTitle : title, systemImage: isCopied ? "checkmark" : "doc.on.doc")
                .contentTransition(reduceMotion ? .identity : .symbolEffect(.replace))
        }
        .accessibilityLabel(isCopied ? "Copied" : spokenTitle ?? title)
        .animation(reduceMotion ? nil : .snappy(duration: 0.22), value: isCopied)
    }

    /// Started by the tap: a long chat brings many of these buttons into sight.
    private func showCopied() {
        let now = Date.now
        copiedAt = now
        Task {
            try? await Task.sleep(for: .seconds(2))
            // A later tap has its own two seconds.
            if copiedAt == now { copiedAt = nil }
        }
    }
}
