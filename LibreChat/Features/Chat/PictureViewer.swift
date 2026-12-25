import ImageIO
import QuickLook
import SwiftUI
import UniformTypeIdentifiers

/// Opens a picture of the chat in the system viewer, which brings zoom,
/// sharing and saving.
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
    @State private var opened: URL?
    @State private var isOpening = false
    @State private var couldNotOpen = false

    func body(content: Content) -> some View {
        content
            .environment(\.openPicture, OpenPictureAction { url, name in
                guard opened == nil, !isOpening else { return }
                isOpening = true
                defer { isOpening = false }
                guard let data = await fetchServerImage(url),
                      let file = await Task.detached(operation: { PictureFile.write(data, name: name) }).value else {
                    couldNotOpen = true
                    return
                }
                opened = file
            })
            .quickLookPreview($opened)
            .onChange(of: opened) { previous, current in
                guard let previous, previous != current else { return }
                PictureFile.remove(previous)
            }
            .alert("The picture could not be opened", isPresented: $couldNotOpen) {
                Button("OK", role: .cancel) {}
            } message: {
                Text("Check your connection and try again.")
            }
    }
}

/// The viewer reads from a file. It lives only while the picture is open.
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
