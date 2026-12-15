import Foundation
import ImageIO
import UniformTypeIdentifiers

struct ShareDraft: Codable, Equatable {
    static let maxBytes = 32 * 1024 * 1024
    static let textLimit = 64 * 1024
    static var inbox: URL? {
        FileManager.default.containerURL(
            forSecurityApplicationGroupIdentifier: "group.com.berry13.librechat.app"
        )?.appendingPathComponent("Inbox", isDirectory: true)
    }

    let id: UUID
    let created: Date
    var text = ""
    var images: [String] = []

    func directory(in root: URL) -> URL {
        root.appendingPathComponent(id.uuidString, isDirectory: true)
    }

    func publish(in root: URL) throws {
        let folder = directory(in: root)
        try validate(folder)
        try JSONEncoder().encode(self).write(
            to: folder.appendingPathComponent("draft.json"),
            options: [.atomic, .completeFileProtection]
        )
    }

    private func validate(_ folder: URL) throws {
        guard images.count <= 5, text.utf8.count <= Self.textLimit,
              !images.isEmpty || !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { throw CocoaError(.fileReadCorruptFile) }
        var remaining = Self.maxBytes
        for name in images {
            guard name == (name as NSString).lastPathComponent,
                  UUID(uuidString: (name as NSString).deletingPathExtension) != nil
            else { throw CocoaError(.fileReadCorruptFile) }
            let url = folder.appendingPathComponent(name)
            let values = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey])
            guard values.isRegularFile == true, values.isSymbolicLink != true,
                  let size = values.fileSize, size > 0, size <= remaining,
                  let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                  let type = CGImageSourceGetType(source),
                  UTType(type as String)?.conforms(to: .image) == true,
                  CGImageSourceGetCount(source) > 0
            else { throw CocoaError(.fileReadCorruptFile) }
            remaining -= size
        }
    }

    static func pending(in root: URL, now: Date = Date()) -> [Self] {
        let files = FileManager.default
        let folders = try? files.contentsOfDirectory(at: root, includingPropertiesForKeys: [.creationDateKey])
        return (folders ?? []).compactMap { folder -> Self? in
            guard UUID(uuidString: folder.lastPathComponent) != nil else { return nil }
            let cutoff = now.addingTimeInterval(-86400)
            if let date = try? folder.resourceValues(forKeys: [.creationDateKey]).creationDate, date < cutoff {
                try? files.removeItem(at: folder)
                return nil
            }
            let manifest = folder.appendingPathComponent("draft.json")
            guard let data = try? Data(contentsOf: manifest),
                  let draft = try? JSONDecoder().decode(Self.self, from: data),
                  draft.id.uuidString == folder.lastPathComponent else { return nil }
            guard draft.created >= cutoff else {
                try? files.removeItem(at: folder)
                return nil
            }
            guard (try? draft.validate(folder)) != nil else { return nil }
            return draft
        }.sorted { $0.created < $1.created }
    }
}
