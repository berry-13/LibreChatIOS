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

    // Only the app imports. A process-local claim coordinates its windows
    // without leaving a stale on-disk lock after termination.
    @MainActor private static var importing: Set<UUID> = []

    @MainActor func claim(in root: URL) -> Bool {
        guard Self.pending(in: root).contains(self) else { return false }
        return Self.importing.insert(id).inserted
    }

    @MainActor func release() {
        Self.importing.remove(id)
    }

    let id: UUID
    let created: Date
    var text = ""
    var images: [String] = []

    func directory(in root: URL) -> URL {
        root.appendingPathComponent(id.uuidString, isDirectory: true)
    }

    func prepare(in root: URL) throws {
        var inbox = root
        let files = FileManager.default
        try files.createDirectory(at: inbox, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try inbox.setResourceValues(values)
        try files.createDirectory(at: directory(in: root), withIntermediateDirectories: false,
                                  attributes: [.protectionKey: FileProtectionType.complete])
    }

    mutating func recordStagedImage(in root: URL) throws {
        let name = images.removeFirst()
        if images.isEmpty && text.isEmpty {
            try FileManager.default.removeItem(at: directory(in: root))
        } else {
            try publish(in: root)
            try? FileManager.default.removeItem(at: directory(in: root).appendingPathComponent(name))
        }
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
