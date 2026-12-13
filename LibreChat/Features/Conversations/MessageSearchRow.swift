import LibreChatDomain
import SwiftUI

struct MessageSearchRow: View {
    let result: MessageSearchResult

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline) {
                Text(result.conversationTitle)
                    .font(.body.weight(.semibold))
                    .lineLimit(1)
                Spacer(minLength: 12)
                if let createdAt = result.message.createdAt {
                    Text(createdAt, style: .relative)
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
            }
            Text(result.message.author.displayName)
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
            Text(result.message.plainText)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .lineLimit(3)
        }
        .padding(.vertical, 5)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(
            "\(result.conversationTitle). \(result.message.author.displayName). \(result.message.plainText)"
        )
        .accessibilityHint("Opens this conversation and focuses the matched message.")
    }
}
