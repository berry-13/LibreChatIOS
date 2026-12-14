import Foundation
import Testing
@testable import LibreChatProtocol

struct FileTrashContractTests {
    @Test func trashRoutesMatchTheWebAndNeverReplay() {
        let trash = LibreChatFileTrashAPI.moveToTrash(fileID: "f/1")
        #expect(trash.method == .post)
        #expect(trash.pathComponents == ["api", "files", "trash", "f/1"])
        #expect(trash.retryPolicy == .never)

        let restore = LibreChatFileTrashAPI.restore(fileID: "f1")
        #expect(restore.method == .post)
        #expect(restore.pathComponents == ["api", "files", "trash", "f1", "restore"])

        let purge = LibreChatFileTrashAPI.purge(fileID: "f1")
        #expect(purge.method == .delete)
        #expect(purge.pathComponents == ["api", "files", "trash", "f1"])

        let list = LibreChatFileTrashAPI.list(cursor: "c")
        #expect(list.path == "api/files/trash")
        #expect(list.queryItems == [URLQueryItem(name: "paged", value: "true"), URLQueryItem(name: "cursor", value: "c")])
    }

    @Test func trashPageDecodesTheWebShape() throws {
        let page = try JSONDecoder().decode(TrashPageDTO.self, from: Data("""
        {"files":[{"file_id":"f1","filename":"stored.pdf","originalName":"Report.pdf","bytes":10,
          "type":"application/pdf","trashedAt":"2026-12-14T10:00:00.000Z","purgeAfter":"2027-01-13T10:00:00.000Z"}],
         "nextCursor":null,"total":1}
        """.utf8))
        let file = try #require(page.files.first)
        #expect(file.displayName == "Report.pdf")
        #expect(file.purgeDate != nil)
        #expect(page.nextCursor == nil)
    }
}
