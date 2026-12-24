import DesignKit
import ImageIO
import LibreChatDomain
import SwiftUI
import UIKit

struct UploadChip: View {
    let upload: PendingUpload
    let cancel: () -> Void
    let retry: () -> Void
    let reconcile: () -> Void

    @State private var thumbnail: UIImage?

    /// Human-readable size when the server reported one, keeping the card's
    /// second line informative without another layout pass.
    private var sizeLine: String? {
        guard let bytes = upload.remoteFile?.bytes, bytes > 0 else { return nil }
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        return formatter.string(fromByteCount: bytes)
    }

    var body: some View {
        HStack(spacing: 10) {
            statusIcon
                .frame(width: 34, height: 34)
                .background(thumbnail == nil ? Color.secondary.opacity(0.16) : Color.clear, in: Circle())
                .task(id: upload.localURL) {
                    guard thumbnail == nil,
                          upload.width != nil, upload.height != nil else { return }
                    // A highly compressed staged image can decompress to
                    // hundreds of MB at full resolution; the chip renders at
                    // ~34pt, so decode a pixel-limited thumbnail instead.
                    guard let source = CGImageSourceCreateWithURL(upload.localURL as CFURL, nil) else { return }
                    let options: [CFString: Any] = [
                        kCGImageSourceCreateThumbnailFromImageAlways: true,
                        kCGImageSourceCreateThumbnailWithTransform: true,
                        kCGImageSourceShouldCacheImmediately: true,
                        kCGImageSourceThumbnailMaxPixelSize: 240,
                    ]
                    guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return }
                    thumbnail = UIImage(cgImage: cgImage)
                }

            VStack(alignment: .leading, spacing: 1) {
                Text(upload.filename)
                    .font(.footnote.weight(.medium))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(statusLine)
                    .font(.caption2)
                    .foregroundStyle(upload.remoteFile?.warningText == nil ? Color.secondary : Color.orange)
                    .lineLimit(1)
            }

            Spacer(minLength: 4)

            trailingControl
        }
        .padding(.leading, 8)
        .padding(.trailing, 10)
        .padding(.vertical, 7)
        .frame(minWidth: 210, maxWidth: 300)
        .background(
            Color(uiColor: .systemBackground).opacity(0.94),
            in: RoundedRectangle(cornerRadius: 18, style: .continuous)
        )
        .composerChrome(in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Attachment \(upload.filename)")
        .accessibilityValue(statusLine)
    }

    private var statusLine: String {
        if let warning = upload.remoteFile?.warningText { return warning }
        switch upload.state {
        case .staged:
            return "Preparing…"
        case .uploading:
            if let sizeLine {
                return "\(sizeLine) · Uploading…"
            }
            return "Uploading…"
        case .completed:
            return sizeLine ?? "Attached"
        case .failed:
            return "Upload failed"
        case .deliveryUncertain:
            return "Delivery uncertain"
        case .attached, .queued, .cancelled:
            return sizeLine ?? "Attached"
        }
    }

    @ViewBuilder
    private var statusIcon: some View {
        if let thumbnail {
            Image(uiImage: thumbnail)
                .resizable()
                .scaledToFill()
                .clipShape(Circle())
                .overlay {
                    if upload.state == .uploading {
                        // The determinate ring stays readable over the image.
                        ZStack {
                            Circle().fill(Color(uiColor: .systemBackground).opacity(0.6))
                            ProgressView(value: max(0.02, upload.progress))
                                .progressViewStyle(.circular)
                                .tint(.primary)
                        }
                    }
                }
                .accessibilityHidden(true)
        } else {
            glyphStatusIcon
        }
    }

    @ViewBuilder
    private var glyphStatusIcon: some View {
        switch upload.state {
        case .uploading:
            // Real progress: a determinate ring driven by the transport's
            // byte counts, not a looping placeholder spinner.
            ProgressView(value: max(0.02, upload.progress))
                .progressViewStyle(.circular)
                .tint(.primary)
                .accessibilityHidden(true)
        case .completed:
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(.green)
                .accessibilityHidden(true)
        case .failed:
            Image(systemName: "exclamationmark.circle.fill")
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(.red)
                .accessibilityHidden(true)
        case .deliveryUncertain:
            Image(systemName: "questionmark.circle.fill")
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(.orange)
                .accessibilityHidden(true)
        case .staged:
            Image(systemName: "doc")
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(.primary)
                .accessibilityHidden(true)
        case .attached, .queued, .cancelled:
            Image(systemName: "doc")
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(.primary)
                .accessibilityHidden(true)
        }
    }

    @ViewBuilder
    private var trailingControl: some View {
        switch upload.state {
        case .failed:
            Button("Retry", action: retry)
                .font(.caption.weight(.medium))
        case .deliveryUncertain:
            Button("Check", action: reconcile)
                .font(.caption.weight(.medium))
                .accessibilityHint("Checks LibreChat for the original upload without sending the file again.")
        case .staged, .uploading, .completed, .attached, .queued, .cancelled:
            if upload.state == .staged || upload.state == .uploading
                || upload.state == .deliveryUncertain {
                Button(action: cancel) {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 17))
                        .foregroundStyle(.secondary)
                }
                .accessibilityLabel(
                    upload.state == .deliveryUncertain
                        ? "Remove uncertain \(upload.filename) attachment"
                        : "Cancel \(upload.filename) upload"
                )
            }
        }
    }
}
