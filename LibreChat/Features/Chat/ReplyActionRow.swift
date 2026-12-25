import SwiftUI

/// The actions people use most, in sight under a finished reply. Everything
/// else is in the menu at the end.
struct ReplyActionRow<MoreActions: View>: View {
    /// Nothing to copy without an answer.
    let answer: (() -> String)?
    let regenerate: (() -> Void)?
    let readAloud: ReadAloudActionPresentation?
    let onReadAloud: () -> Void
    @ViewBuilder let moreActions: MoreActions
    @ScaledMetric(relativeTo: .callout) private var iconWidth: CGFloat = 20

    var body: some View {
        // Large icons outgrow their touch area and keep a gap of their own.
        HStack(spacing: max(0, iconWidth - 28)) {
            if let answer, !Without.copy {
                CopyButton(title: "Copy", spokenTitle: "Copy answer", text: answer())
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
        .font(.callout.weight(.medium))
        .buttonStyle(QuietActionButtonStyle())
        // The first icon starts where the text does, not its touch area.
        .padding(.leading, min(0, (iconWidth - 44) / 2))
        .accessibilityElement(children: .contain)
    }
}
