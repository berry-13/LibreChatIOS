import UIKit
import XCTest
@testable import LibreChat

final class ShareDraftTests: XCTestCase {
    @MainActor
    func testInterruptedImportKeepsOnlyRemainingContent() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        var draft = ShareDraft(id: UUID(), created: Date(), text: "Caption")
        try draft.prepare(in: root)
        XCTAssertEqual(try root.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup, true)
        let image = UIGraphicsImageRenderer(size: CGSize(width: 2, height: 2)).pngData { _ in }
        for _ in 0..<2 {
            let name = UUID().uuidString + ".png"
            try image.write(to: draft.directory(in: root).appendingPathComponent(name))
            draft.images.append(name)
        }
        try draft.publish(in: root)
        XCTAssertTrue(draft.claim(in: root))
        defer { draft.release() }
        XCTAssertFalse(draft.claim(in: root))
        try draft.recordStagedImage(in: root)
        let restored = try XCTUnwrap(ShareDraft.pending(in: root).first)
        XCTAssertEqual(restored.images.count, 1)
        XCTAssertEqual(restored.text, "Caption")
        XCTAssertEqual(restored.images, draft.images)
    }

    func testIncompleteShareIsInvisibleAndExpiredDraftIsRemoved() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let now = Date()
        var draft = ShareDraft(id: UUID(), created: now, text: "Hello")
        let folder = draft.directory(in: root)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        draft.images = [UUID().uuidString + ".jpg", UUID().uuidString + ".png"]
        XCTAssertThrowsError(try draft.publish(in: root))
        XCTAssertTrue(ShareDraft.pending(in: root).isEmpty)
        draft.images = []
        try draft.publish(in: root)
        XCTAssertEqual(ShareDraft.pending(in: root), [draft])
        XCTAssertTrue(ShareDraft.pending(in: root, now: now.addingTimeInterval(86401)).isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path))
    }
}
