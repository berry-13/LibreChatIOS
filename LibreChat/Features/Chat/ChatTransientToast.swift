import DesignKit
import LibreChatDomain
import SwiftUI
import UIKit

/// A self-dismissing notice capsule floating above the composer. Used for
/// transient rejections only, persistent errors keep their own strip.
struct ChatTransientToast: View {
    let message: String
    let dismiss: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "info.circle")
                .font(.footnote.weight(.medium))
                .foregroundStyle(Color.hint)
                .accessibilityHidden(true)
            Text(message)
                .font(.footnote)
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 6)
            Button(action: dismiss) {
                Image(systemName: "xmark")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Color.hint)
                    .frame(width: 36, height: 36)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Dismiss notice")
        }
        .padding(.leading, 14)
        .padding(.trailing, 4)
        .padding(.vertical, 4)
        .adaptiveGlass(in: Capsule())
        .shadow(color: .black.opacity(0.2), radius: 14, y: 6)
        .padding(.horizontal, 16)
        .padding(.bottom, 4)
        .accessibilityElement(children: .contain)
        .accessibilityAction(.escape) { dismiss() }
        .accessibilityIdentifier("chat-transient-toast")
    }
}
