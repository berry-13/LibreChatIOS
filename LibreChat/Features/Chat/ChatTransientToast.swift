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
            Image(systemName: "tray.full")
                .font(.footnote.weight(.medium))
                .foregroundStyle(.secondary)
            Text(message)
                .font(.footnote)
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 6)
            Button(action: dismiss) {
                Image(systemName: "xmark")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 26, height: 26)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Dismiss")
        }
        .padding(.leading, 14)
        .padding(.trailing, 6)
        .padding(.vertical, 8)
        .background(
            Color(uiColor: .systemBackground).opacity(0.94),
            in: Capsule()
        )
        .adaptiveInteractiveGlass(in: Capsule())
        .shadow(color: .black.opacity(0.2), radius: 14, y: 6)
        .padding(.horizontal, 16)
        .padding(.bottom, 4)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(message)
        .accessibilityIdentifier("chat-transient-toast")
    }
}
