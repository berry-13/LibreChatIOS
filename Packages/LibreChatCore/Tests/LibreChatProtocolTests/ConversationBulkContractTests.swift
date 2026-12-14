import Foundation
import Testing
@testable import LibreChatProtocol

struct ConversationBulkContractTests {
    @Test func archiveAllAndDeleteAllHitTheWebRoutesOnce() throws {
        let archive = LibreChatConversationBulkAPI.archiveAll()
        #expect(archive.method == .post)
        #expect(archive.path == "api/convos/archive/all")
        #expect(archive.retryPolicy == .never)
        let result = try JSONDecoder().decode(ArchiveAllResultDTO.self, from: Data(#"{"archivedCount":3}"#.utf8))
        #expect(result.archivedCount == 3)

        let delete = LibreChatConversationBulkAPI.deleteAll()
        #expect(delete.method == .delete)
        #expect(delete.path == "api/convos/all")
        #expect(delete.retryPolicy == .never)
    }
}
