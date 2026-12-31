import DesignKit
import LibreChatDomain
import SwiftUI
import UIKit

/// One attachment in the message box: a picture as a square, anything else as
/// a card with its name. Both can always be taken out again.
struct UploadChip: View {
    static let side: CGFloat = 72
    /// Follows the round corner of the message box around it.
    static let cornerRadius: CGFloat = 16

    let upload: PendingUpload
    let cancel: () -> Void
    let retry: () -> Void
    let reconcile: () -> Void

    @Environment(\.fetchServerImage) private var fetchServerImage
    @State private var thumbnail: UIImage?
    @State private var session = 0

    private var isPicture: Bool { upload.width != nil && upload.height != nil }

    private var needsAttention: Bool {
        upload.state == .failed || upload.state == .deliveryUncertain
    }

    private var isWaiting: Bool {
        upload.state == .staged || upload.state == .uploading
    }

    var body: some View {
        Group {
            if isPicture { pictureTile } else { fileCard }
        }
        .overlay(alignment: .topTrailing) {
            AttachmentRemoveButton(label: "Remove \(upload.filename)", action: cancel)
        }
        .accessibilityElement(children: .contain)
        .task(id: upload.localURL) {
            guard thumbnail == nil, isPicture else { return }
            let file = upload.localURL
            session = ChatPictureStore.session
            // Large enough to stand in for the sent picture in the chat.
            thumbnail = await Task.detached {
                ChatPictureStore.downsampled(fileAt: file, maxPixel: 1_024)
            }.value
            if thumbnail == nil, let url = upload.remoteFile?.pictureURL {
                // A file from the library was never on this phone.
                thumbnail = await ChatPictureStore.load(url, fetch: fetchServerImage)
            } else {
                handOverToChat()
            }
        }
        .onChange(of: upload.remoteFile?.filepath) { handOverToChat() }
    }

    /// The chat shows this copy the moment the message is sent, instead of
    /// loading from the server what the phone already has.
    private func handOverToChat() {
        guard let thumbnail, let url = upload.remoteFile?.pictureURL else { return }
        ChatPictureStore.remember(thumbnail, for: url, session: session)
    }

    // MARK: - Picture

    private var pictureTile: some View {
        Color(uiColor: .secondarySystemFill)
            .overlay {
                if let thumbnail {
                    Image(uiImage: thumbnail).resizable().scaledToFill().accessibilityHidden(true)
                } else if !needsAttention, !isWaiting {
                    Image(systemName: "photo").foregroundStyle(.secondary).accessibilityHidden(true)
                }
            }
            .overlay {
                if needsAttention {
                    Button(action: upload.state == .failed ? retry : reconcile) {
                        Image(systemName: upload.state == .failed ? "arrow.clockwise" : "questionmark")
                            .font(.system(size: 20, weight: .semibold))
                            .foregroundStyle(.white)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .background(Color.black.opacity(0.55))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(
                        upload.state == .failed
                            ? "Try again, \(upload.filename)"
                            : "Check upload, \(upload.filename)"
                    )
                    .accessibilityHint(attentionHint)
                } else if isWaiting {
                    ZStack {
                        Color.black.opacity(0.35)
                        progressRing.tint(.white)
                    }
                }
            }
            .frame(width: Self.side, height: Self.side)
            .clipShape(RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous))
            .background {
                Color.clear
                    .accessibilityElement()
                    .accessibilityLabel("Attachment \(upload.filename)")
                    .accessibilityValue(statusLine)
            }
    }

    // MARK: - File

    private var fileCard: some View {
        HStack(spacing: 10) {
            Group {
                if isWaiting {
                    progressRing.tint(.primary)
                } else {
                    Image(systemName: needsAttention ? "exclamationmark" : "doc")
                        .font(.system(size: 17, weight: .medium))
                        .foregroundStyle(needsAttention ? Color.red : Color.primary)
                }
            }
            .frame(width: 40, height: 40)
            .background(Color.secondary.opacity(0.16), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 2) {
                Text(upload.filename)
                    .font(.footnote.weight(.medium))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(statusLine)
                    .font(.caption)
                    .foregroundStyle(upload.remoteFile?.warningText == nil ? Color.secondary : Color.orange)
                    .lineLimit(1)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Attachment \(upload.filename)")
            .accessibilityValue(statusLine)

            if needsAttention {
                Button(upload.state == .failed ? "Try again" : "Check") {
                    upload.state == .failed ? retry() : reconcile()
                }
                .font(.footnote.weight(.medium))
                .frame(minHeight: 44)
                .accessibilityHint(attentionHint)
            }
        }
        .padding(.leading, 12)
        // Room for the remove button in the corner.
        .padding(.trailing, 32)
        .padding(.vertical, 8)
        .frame(minWidth: 150, maxWidth: 280, minHeight: Self.side, alignment: .leading)
        .background(
            Color(uiColor: .secondarySystemFill),
            in: RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous)
        )
    }

    // MARK: - State

    private var progressRing: some View {
        // Driven by the bytes that were sent, not a looping spinner.
        ProgressView(value: max(0.02, upload.progress))
            .progressViewStyle(.circular)
            .accessibilityHidden(true)
    }

    private var attentionHint: String {
        upload.state == .failed
            ? "Uploads \(upload.filename) again."
            : "Checks whether the file arrived, without sending it again."
    }

    private var statusLine: String {
        if let warning = upload.remoteFile?.warningText { return warning }
        switch upload.state {
        case .staged: return "Preparing…"
        case .uploading: return "Uploading…"
        case .failed: return "Upload failed"
        case .deliveryUncertain: return "Not confirmed"
        case .completed, .attached, .queued, .cancelled:
            guard let bytes = upload.remoteFile?.bytes, bytes > 0 else { return "Attached" }
            return ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
        }
    }
}

/// A pick that is still being loaded, for instance from iCloud.
struct PreparingAttachmentTile: View {
    let cancel: () -> Void

    var body: some View {
        Color(uiColor: .secondarySystemFill)
            .overlay { ProgressView() }
            .frame(width: UploadChip.side, height: UploadChip.side)
            .clipShape(RoundedRectangle(cornerRadius: UploadChip.cornerRadius, style: .continuous))
            .accessibilityElement()
            .accessibilityLabel("Preparing attachment")
            .overlay(alignment: .topTrailing) {
                AttachmentRemoveButton(label: "Stop preparing attachments", action: cancel)
            }
    }
}

private struct AttachmentRemoveButton: View {
    let label: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "xmark")
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: 22, height: 22)
                .background(.black.opacity(0.7), in: Circle())
                // Its edge stays visible on a dark photo.
                .overlay { Circle().strokeBorder(.white.opacity(0.5), lineWidth: 1) }
                .padding(5)
                .frame(width: 44, height: 44, alignment: .topTrailing)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }
}
