import XCTest
@testable import LibreChat

final class ShareDraftTests: XCTestCase {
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
