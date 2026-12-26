import ImageIO
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Opens a picture of the chat large, with zoom, sharing and saving.
struct OpenPictureAction {
    let open: @MainActor (URL, String) async -> Void

    @MainActor
    func callAsFunction(_ url: URL, name: String) async { await open(url, name) }
}

private struct OpenPictureKey: EnvironmentKey {
    static var defaultValue: OpenPictureAction? { nil }
}

extension EnvironmentValues {
    /// Nil where no viewer is present; pictures are then not tappable.
    var openPicture: OpenPictureAction? {
        get { self[OpenPictureKey.self] }
        set { self[OpenPictureKey.self] = newValue }
    }
}

extension View {
    /// Belongs on the screen, not on a row: a row that scrolls away while a
    /// reply arrives would take the open picture with it.
    func pictureViewer() -> some View { modifier(PictureViewer()) }
}

private struct PictureViewer: ViewModifier {
    @Environment(\.fetchServerImage) private var fetchServerImage
    @State private var opened: OpenedPicture?
    @State private var isOpening = false
    @State private var couldNotOpen = false

    func body(content: Content) -> some View {
        content
            .environment(\.openPicture, OpenPictureAction { url, name in
                guard opened == nil, !isOpening else { return }
                isOpening = true
                defer { isOpening = false }
                guard let data = await fetchServerImage(url),
                      let picture = await Task.detached(operation: {
                          ChatPictureStore.downsampled(data, maxPixel: 4_096)
                      }).value else {
                    couldNotOpen = true
                    return
                }
                opened = OpenedPicture(picture: picture, data: data, name: name)
            })
            .fullScreenCover(item: $opened) { PictureScreen(opened: $0) }
            .alert("The picture could not be opened", isPresented: $couldNotOpen) {
                Button("OK", role: .cancel) {}
            } message: {
                Text("Check your connection and try again.")
            }
    }
}

private struct OpenedPicture: Identifiable {
    let id = UUID()
    let picture: UIImage
    let data: Data
    let name: String
}

private struct PictureScreen: View {
    let opened: OpenedPicture

    @Environment(\.dismiss) private var dismiss
    @State private var file: URL?

    private var barBackground: Visibility {
        if #available(iOS 26, *) { .hidden } else { .visible }
    }

    var body: some View {
        NavigationStack {
            ZoomablePicture(picture: opened.picture, name: opened.name) { dismiss() }
                .ignoresSafeArea()
                .background(Color.black.ignoresSafeArea())
                .navigationBarTitleDisplayMode(.inline)
                .toolbarBackground(barBackground, for: .navigationBar)
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        Button("Close", systemImage: "xmark") { dismiss() }
                            .keyboardShortcut(.cancelAction)
                    }
                    ToolbarItem(placement: .topBarTrailing) {
                        if let file {
                            ShareLink(
                                item: file,
                                preview: SharePreview(opened.name, image: Image(uiImage: opened.picture))
                            )
                        }
                    }
                }
        }
        .preferredColorScheme(.dark)
        .accessibilityAction(.escape) { dismiss() }
        .task {
            let (data, name) = (opened.data, opened.name)
            let written = await Task.detached { PictureFile.write(data, name: name) }.value
            if Task.isCancelled {
                if let written { PictureFile.remove(written) }
            } else {
                file = written
            }
        }
        .onDisappear {
            if let file { PictureFile.remove(file) }
        }
    }
}

private struct ZoomablePicture: UIViewRepresentable {
    let picture: UIImage
    let name: String
    let close: () -> Void

    func makeUIView(context: Context) -> PictureScrollView {
        PictureScrollView(picture: picture, name: name, close: close)
    }

    func updateUIView(_ view: PictureScrollView, context: Context) {}
}

/// Pinch or double tap to zoom; a swipe down closes the picture while it is
/// not zoomed.
private final class PictureScrollView: UIScrollView, UIScrollViewDelegate {
    private let pictureView: UIImageView
    private let close: () -> Void
    private lazy var closingSwipe: UISwipeGestureRecognizer = {
        let swipe = UISwipeGestureRecognizer(target: self, action: #selector(swipedDown))
        swipe.direction = .down
        return swipe
    }()
    private var fittedSize = CGSize.zero

    init(picture: UIImage, name: String, close: @escaping () -> Void) {
        pictureView = UIImageView(image: picture)
        self.close = close
        super.init(frame: .zero)
        delegate = self
        maximumZoomScale = 5
        isScrollEnabled = false
        showsVerticalScrollIndicator = false
        showsHorizontalScrollIndicator = false
        contentInsetAdjustmentBehavior = .never
        pictureView.isAccessibilityElement = true
        pictureView.accessibilityTraits = .image
        pictureView.accessibilityLabel = "Picture, \(name)"
        addSubview(pictureView)
        addGestureRecognizer(closingSwipe)
        let doubleTap = UITapGestureRecognizer(target: self, action: #selector(doubleTapped))
        doubleTap.numberOfTapsRequired = 2
        addGestureRecognizer(doubleTap)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func layoutSubviews() {
        super.layoutSubviews()
        if fittedSize != bounds.size, bounds.width > 0, let size = pictureView.image?.size, size.width > 0, size.height > 0 {
            fittedSize = bounds.size
            zoomScale = 1
            let scale = min(bounds.width / size.width, bounds.height / size.height)
            pictureView.frame = CGRect(x: 0, y: 0, width: size.width * scale, height: size.height * scale)
            contentSize = pictureView.frame.size
        }
        let side = max(0, (bounds.width - contentSize.width) / 2)
        let top = max(0, (bounds.height - contentSize.height) / 2)
        let centred = UIEdgeInsets(top: top, left: side, bottom: top, right: side)
        if contentInset != centred {
            contentInset = centred
            if zoomScale == 1 { contentOffset = CGPoint(x: -side, y: -top) }
        }
    }

    func viewForZooming(in scrollView: UIScrollView) -> UIView? { pictureView }

    func scrollViewDidZoom(_ scrollView: UIScrollView) {
        isScrollEnabled = zoomScale > 1.01
        closingSwipe.isEnabled = !isScrollEnabled
    }

    @objc private func swipedDown() { close() }

    @objc private func doubleTapped(_ tap: UITapGestureRecognizer) {
        let animated = !UIAccessibility.isReduceMotionEnabled
        guard zoomScale <= 1.01 else { return setZoomScale(1, animated: animated) }
        let point = tap.location(in: pictureView)
        let size = CGSize(width: bounds.width / 2.5, height: bounds.height / 2.5)
        zoom(to: CGRect(
            x: point.x - size.width / 2, y: point.y - size.height / 2, width: size.width, height: size.height
        ), animated: animated)
    }
}

/// What the share button hands out. It lives only while the picture is open.
enum PictureFile {
    static func write(_ data: Data, name: String) -> URL? {
        // The server may have changed the format, so the ending follows the
        // data and not the name.
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let type = CGImageSourceGetType(source).flatMap({ UTType($0 as String) }),
              let ending = type.preferredFilenameExtension else { return nil }
        let stem = ((name as NSString).lastPathComponent as NSString).deletingPathExtension
        let folder = FileManager.default.temporaryDirectory
            .appending(path: "opened-picture-\(UUID().uuidString)", directoryHint: .isDirectory)
        let file = folder.appending(path: "\(stem.isEmpty ? "Picture" : String(stem.prefix(100))).\(ending)")
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try data.write(to: file, options: [.atomic, .completeFileProtectionUnlessOpen])
            return file
        } catch {
            try? FileManager.default.removeItem(at: folder)
            return nil
        }
    }

    static func remove(_ file: URL) {
        try? FileManager.default.removeItem(at: file.deletingLastPathComponent())
    }
}
