import LibreChatDomain
import SwiftUI

/// Larger floating new-chat pill with icon and label, anchored
/// bottom-leading on the conversation list. Both the fill and the content
/// invert with the theme tokens (primary / systemBackground), so the pill
/// stays fully legible in light and dark mode; a quiet press-scale gives the
/// same tactile feedback as the composer controls.
struct NewChatFloatingButton: View {
    let action: @MainActor () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 9) {
                Image(systemName: "square.and.pencil")
                    .font(.system(size: 19, weight: .medium))
                    .foregroundStyle(Color(uiColor: .systemBackground))
                Text("New chat")
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(Color(uiColor: .systemBackground))
                    .lineLimit(1)
                    .fixedSize()
            }
            .padding(.horizontal, 18)
            .frame(height: 50)
            .background(Color.primary, in: Capsule())
            .shadow(color: .black.opacity(0.22), radius: 14, y: 6)
            .contentShape(Capsule())
        }
        .buttonStyle(PressingScaleButtonStyle())
        .accessibilityLabel("New chat")
        .accessibilityHint("Starts a fresh chat with the most recently used model or agent.")
        .accessibilityIdentifier("new-chat-button")
    }
}
