import ImageIO
import LibreChatDomain
import SwiftUI
import UIKit

extension UploadedFile {
    /// Where to load this file from when it can be shown as a picture.
    /// Stores without a web address ("vectordb") and drawings the system
    /// cannot decode stay ordinary files.
    var pictureURL: URL? {
        guard let type = mimeType?.lowercased(), type.hasPrefix("image/"), !type.contains("svg"),
              let filepath, filepath.hasPrefix("/") || filepath.hasPrefix("https://") || filepath.hasPrefix("http://")
        else { return nil }
        return URL(string: filepath)
    }

    var pictureSize: CGSize? {
        guard let width, let height, width > 0, height > 0 else { return nil }
        return CGSize(width: width, height: height)
    }
}

/// Pictures of the open account, in memory only: scrolling back must not load
/// them again, and one just sent appears from the copy on the phone.
@MainActor
enum ChatPictureStore {
    private static let pictures: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.totalCostLimit = 96 * 1_048_576
        return cache
    }()
    /// Changes with the account. A picture that was still being prepared for
    /// the account before is not kept.
    private(set) static var session = 0

    static func picture(for url: URL) -> UIImage? {
        pictures.object(forKey: url.absoluteString as NSString)
    }

    static func remember(_ picture: UIImage, for url: URL, session: Int) {
        guard session == Self.session else { return }
        let pixels = picture.size.width * picture.scale * picture.size.height * picture.scale
        pictures.setObject(picture, forKey: url.absoluteString as NSString, cost: Int(pixels) * 4)
    }

    static func load(_ url: URL, fetch: ServerImageFetchAction) async -> UIImage? {
        if let known = picture(for: url) { return known }
        let started = Self.session
        guard let data = await fetch(url),
              let picture = await Task.detached(operation: { downsampled(data) }).value,
              started == Self.session else { return nil }
        remember(picture, for: url, session: started)
        return picture
    }

    static func removeAll() {
        session &+= 1
        pictures.removeAllObjects()
    }

    /// A small file can unpack to hundreds of megabytes, so the decoder is
    /// given a pixel limit instead of the whole picture. The limit covers the
    /// widest place in the chat; the viewer opens the original.
    nonisolated static func downsampled(_ data: Data, maxPixel: Int = 1_400) -> UIImage? {
        CGImageSourceCreateWithData(data as CFData, nil).flatMap { decoded($0, maxPixel: maxPixel) }
    }

    nonisolated static func downsampled(fileAt url: URL, maxPixel: Int) -> UIImage? {
        CGImageSourceCreateWithURL(url as CFURL, nil).flatMap { decoded($0, maxPixel: maxPixel) }
    }

    private nonisolated static func decoded(_ source: CGImageSource, maxPixel: Int) -> UIImage? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary).map { UIImage(cgImage: $0) }
    }
}

/// One picture in the chat. A tap opens it large.
struct MessagePicture: View {
    enum Kind {
        /// The whole picture, as wide as the answer.
        case answer
        /// A sent picture on its own: its own shape, within limits.
        case single
        /// One of several sent pictures.
        case square
    }

    let url: URL
    let name: String
    var size: CGSize?
    var kind: Kind = .answer

    @Environment(\.fetchServerImage) private var fetchServerImage
    @Environment(\.openPicture) private var openPicture
    @State private var loaded: Loaded?
    @State private var didFail = false
    @State private var attempt = 0
    @State private var isOpening = false

    private struct Load: Equatable {
        let url: URL
        let attempt: Int
    }

    private struct Loaded {
        let url: URL
        let picture: UIImage
    }

    private var shown: UIImage? {
        if let loaded, loaded.url == url { return loaded.picture }
        return ChatPictureStore.picture(for: url)
    }

    private var aspect: CGFloat {
        if kind == .square { return 1 }
        let known = size ?? shown?.size ?? CGSize(width: 4, height: 3)
        let ratio = known.width / max(known.height, 1)
        return kind == .single ? min(max(ratio, 0.5), 2.4) : max(ratio, 0.05)
    }

    private var maximumWidth: CGFloat {
        switch kind {
        case .answer, .square: .infinity
        case .single: min(260, 320 * aspect)
        }
    }

    var body: some View {
        Color(uiColor: .secondarySystemFill)
            .aspectRatio(aspect, contentMode: .fit)
            .overlay { content }
            .clipShape(RoundedRectangle(cornerRadius: kind == .square ? 14 : 18, style: .continuous))
            .frame(maxWidth: maximumWidth)
            .task(id: Load(url: url, attempt: attempt)) {
                didFail = false
                let picture = await ChatPictureStore.load(url, fetch: fetchServerImage)
                guard !Task.isCancelled else { return }
                loaded = picture.map { Loaded(url: url, picture: $0) }
                didFail = picture == nil
            }
            // Only the store keeps pictures that are off the screen, so its
            // limit holds in a long chat.
            .onDisappear { loaded = nil }
    }

    @ViewBuilder
    private var content: some View {
        if let shown {
            if let openPicture {
                Button {
                    guard !isOpening else { return }
                    isOpening = true
                    Task {
                        await openPicture(url, name: name)
                        isOpening = false
                    }
                } label: {
                    drawn(shown).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Picture, \(name)")
                .accessibilityHint("Opens the picture large.")
                .accessibilityIdentifier("message-picture")
            } else {
                drawn(shown)
                    .accessibilityElement()
                    .accessibilityLabel("Picture, \(name)")
                    .accessibilityAddTraits(.isImage)
            }
        } else if didFail {
            Button { attempt += 1 } label: {
                VStack(spacing: 6) {
                    Image(systemName: "arrow.clockwise")
                    if kind != .square {
                        Text("Tap to try again").font(.footnote)
                    }
                }
                .foregroundStyle(.primary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Picture not loaded, \(name)")
            .accessibilityHint("Tries to load the picture again.")
        } else {
            ProgressView().accessibilityLabel("Loading picture, \(name)")
        }
    }

    private func drawn(_ picture: UIImage) -> some View {
        Color.clear
            .overlay { Image(uiImage: picture).resizable().scaledToFill() }
            .overlay {
                if isOpening {
                    ProgressView()
                        .padding(10)
                        .background(.regularMaterial, in: Circle())
                }
            }
            .clipped()
    }
}

/// The pictures someone sent, above the text of their message.
struct SentPictures: View {
    let files: [UploadedFile]

    /// Two and four fill their rows as pairs, so they can be larger.
    private var columns: Int { files.count == 2 || files.count == 4 ? 2 : 3 }

    private var rows: [[UploadedFile?]] {
        stride(from: 0, to: files.count, by: columns).map { start in
            let row = files[start ..< min(start + columns, files.count)].map(Optional.some)
            // Blank places keep the squares of a short row the same size.
            return Array(repeating: nil, count: columns - row.count) + row
        }
    }

    var body: some View {
        if files.count == 1, let file = files.first, let url = file.pictureURL {
            MessagePicture(url: url, name: file.filename, size: file.pictureSize, kind: .single)
        } else {
            VStack(alignment: .trailing, spacing: 6) {
                ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                    HStack(spacing: 6) {
                        ForEach(Array(row.enumerated()), id: \.offset) { _, file in
                            if let file, let url = file.pictureURL {
                                MessagePicture(url: url, name: file.filename, kind: .square)
                            } else {
                                Color.clear
                                    .aspectRatio(1, contentMode: .fit)
                                    .accessibilityHidden(true)
                            }
                        }
                    }
                }
            }
            .frame(maxWidth: 300)
        }
    }
}
