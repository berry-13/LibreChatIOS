import SwiftUI
import UIKit

/// Copies text and shows for two seconds that it did. Every copy button in the
/// app is this one, so they share the icon, the words and the movement; the
/// place it sits in only decides the font, the colour and the button style.
struct CopyButton: View {
    let title: String
    /// Shown while `title` is replaced. A value that is its own title, such as
    /// an identifier, stays on screen.
    var copiedTitle = "Copied"
    /// What VoiceOver calls it when the title alone does not say what is copied.
    var spokenTitle: String?
    let text: String
    var onCopy: () -> Void = {}
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var copiedAt: Date?

    var body: some View {
        let isCopied = copiedAt != nil
        Button {
            UIPasteboard.general.string = text
            copiedAt = .now
            UIAccessibility.post(notification: .announcement, argument: "Copied")
            onCopy()
        } label: {
            Label(isCopied ? copiedTitle : title, systemImage: isCopied ? "checkmark" : "doc.on.doc")
                .contentTransition(reduceMotion ? .identity : .symbolEffect(.replace))
        }
        .accessibilityLabel(isCopied ? "Copied" : spokenTitle ?? title)
        .animation(reduceMotion ? nil : .snappy(duration: 0.22), value: isCopied)
        .task(id: copiedAt) {
            guard copiedAt != nil, (try? await Task.sleep(for: .seconds(2))) != nil else { return }
            copiedAt = nil
        }
    }
}
