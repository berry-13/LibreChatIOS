import UIKit
import UniformTypeIdentifiers
import ImageIO

final class ShareViewController: UIViewController {
    private var work: Task<Void, Never>?

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        let message = UILabel()
        message.numberOfLines = 0
        message.textAlignment = .center
        message.text = "Preparing a draft for LibreChat…"
        let button = UIButton(type: .system)
        button.setTitle("Cancel", for: .normal)
        button.addTarget(self, action: #selector(cancel), for: .touchUpInside)
        let stack = UIStackView(arrangedSubviews: [message, button])
        stack.axis = .vertical
        stack.spacing = 20
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            stack.leadingAnchor.constraint(equalTo: view.layoutMarginsGuide.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: view.layoutMarginsGuide.trailingAnchor)
        ])
        work = Task {
            do {
                try await save()
                extensionContext?.completeRequest(returningItems: nil)
            } catch {
                message.text = "Could not save this draft. Share text, a web link or up to five images (32 MB total)."
            }
        }
    }

    @objc private func cancel() {
        work?.cancel()
        extensionContext?.cancelRequest(withError: CocoaError(.userCancelled))
    }

    private func save() async throws {
        let items = extensionContext?.inputItems as? [NSExtensionItem] ?? []
        let providers = items.flatMap { $0.attachments ?? [] }
        guard let root = ShareDraft.inbox, (1...5).contains(providers.count)
        else { throw CocoaError(.fileReadUnsupportedScheme) }
        var draft = ShareDraft(id: UUID(), created: Date())
        let folder = draft.directory(in: root)
        let files = FileManager.default
        try files.createDirectory(at: folder, withIntermediateDirectories: true,
                                  attributes: [.protectionKey: FileProtectionType.complete])
        var published = false
        defer { if !published { try? files.removeItem(at: folder) } }
        var remaining = ShareDraft.maxBytes
        for provider in providers {
            try Task.checkCancellation()
            if provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) {
                let (name, count) = try await copyImage(provider, folder: folder, limit: remaining)
                remaining -= count
                draft.images.append(name)
            } else {
                let isLink = provider.hasItemConformingToTypeIdentifier(UTType.url.identifier)
                let type = isLink ? UTType.url : .plainText
                let item = try await provider.loadItem(forTypeIdentifier: type.identifier, options: nil)
                let value: String
                if isLink, let url = item as? URL, ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
                   url.host != nil {
                    value = url.absoluteString
                } else if !isLink, let string = item as? String {
                    value = string
                } else {
                    throw CocoaError(.fileReadCorruptFile)
                }
                guard value.utf8.count <= ShareDraft.textLimit else { throw CocoaError(.fileReadTooLarge) }
                if !draft.text.isEmpty { draft.text += "\n" }
                draft.text += value
            }
        }
        try Task.checkCancellation()
        try draft.publish(in: root)
        published = true
    }

    private func copyImage(_ provider: NSItemProvider, folder: URL, limit: Int) async throws -> (String, Int) {
        try await withCheckedThrowingContinuation { continuation in
            provider.loadFileRepresentation(forTypeIdentifier: UTType.image.identifier) { url, error in
                do {
                    if let error { throw error }
                    guard let url, let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                          let identifier = CGImageSourceGetType(source),
                          let type = UTType(identifier as String), type.conforms(to: .image),
                          let suffix = type.preferredFilenameExtension else { throw CocoaError(.fileReadCorruptFile) }
                    let name = UUID().uuidString + "." + suffix
                    let destination = folder.appendingPathComponent(name)
                    try Data().write(to: destination, options: .completeFileProtection)
                    let input = try FileHandle(forReadingFrom: url)
                    defer { try? input.close() }
                    let output = try FileHandle(forWritingTo: destination)
                    defer { try? output.close() }
                    var size = 0
                    while let chunk = try input.read(upToCount: 262144), !chunk.isEmpty {
                        size += chunk.count
                        guard size <= limit else { throw CocoaError(.fileReadTooLarge) }
                        try output.write(contentsOf: chunk)
                    }
                    continuation.resume(returning: (name, size))
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }
}
