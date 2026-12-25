import SwiftUI

/// The actions people use most, in sight under a finished reply. Everything
/// else is in the menu at the end.
struct ReplyActionRow<MoreActions: View>: View {
    let answer: String
    let regenerate: (() -> Void)?
    let readAloud: ReadAloudActionPresentation?
    let onReadAloud: () -> Void
    @ViewBuilder let moreActions: MoreActions

    var body: some View {
        HStack(spacing: 0) {
            if !answer.isEmpty {
                CopyButton(title: "Copy", spokenTitle: "Copy answer", text: answer)
                    .labelStyle(.iconOnly)
                    .accessibilityIdentifier("copy-answer")
            }
            if let regenerate {
                Button("Regenerate response", systemImage: "arrow.clockwise", action: regenerate)
                    .labelStyle(.iconOnly)
                    .accessibilityHint("Keeps this response and creates a new branch.")
                    .accessibilityIdentifier("regenerate-answer")
            }
            if let readAloud {
                Button(readAloud.title, systemImage: readAloud.systemImage, action: onReadAloud)
                    .labelStyle(.iconOnly)
                    .accessibilityHint(readAloud.accessibilityHint)
                    .accessibilityIdentifier("read-answer-aloud")
            }
            Menu {
                moreActions
            } label: {
                Image(systemName: "ellipsis")
            }
            .menuStyle(.button)
            .accessibilityLabel("Reply actions")
            .accessibilityIdentifier("reply-actions")
        }
        .font(.subheadline)
        .buttonStyle(QuietActionButtonStyle())
        // The first icon starts where the text does, not its touch area.
        .padding(.leading, -12)
        .accessibilityElement(children: .contain)
    }
}
