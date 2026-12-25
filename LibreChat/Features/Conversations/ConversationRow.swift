import LibreChatDomain
import SwiftUI

/// LibreChat-web's sidebar conversation row (`Convo`): the conversation's
/// own endpoint/entity icon at 18pt, then a quiet single-line title with a
/// pin glyph; date context comes from the surrounding section headers.
struct ConversationRow: View {
    let conversation: LibreChatDomain.Conversation
    /// Resolved catalog option for the row's routing, when the list can
    /// supply one, it carries the agent/spec's own avatar or image.
    var targetOption: ChatTargetOption?
    /// The pull request the conversation opened, as the web's row mark.
    var pullRequest: ConversationPullRequest?
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        HStack(spacing: 8) {
            EndpointBrandIcon(
                endpoint: targetOption?.target.endpoint ?? conversation.target?.endpoint,
                model: targetOption?.target.model ?? conversation.model,
                iconURL: targetOption?.iconURL,
                iconEndpoint: targetOption?.iconEndpoint,
                size: 18
            )
            .accessibilityHidden(true)

            Text(conversation.title)
                .font(.callout)
                .lineLimit(dynamicTypeSize.isAccessibilitySize ? 2 : 1)
            if conversation.pinned == true {
                Image(systemName: "pin.fill")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }
            Spacer(minLength: 0)
            if let pullRequest {
                PullRequestIcon(presentation: pullRequest.presentation)
                    .font(.caption)
            }
            if conversation.isUnseen {
                Circle()
                    .fill(Color.accentColor)
                    .frame(width: 8, height: 8)
                    .accessibilityHidden(true)
            }
        }
        .accessibilityValue(
            [conversation.isUnseen ? "Unread" : nil, conversation.pinned == true ? "Pinned" : nil, pullRequest?.summary]
                .compactMap { $0 }
                .joined(separator: ", ")
        )
        .contentShape(Rectangle())
    }
}
