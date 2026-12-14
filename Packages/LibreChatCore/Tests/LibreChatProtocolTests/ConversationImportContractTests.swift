import Foundation
import Testing
@testable import LibreChatProtocol

struct ConversationImportContractTests {
    @Test func importSendsTheExportAsTheFilePartOnce() throws {
        let export = Data(#"[{"title":"Chat"}]"#.utf8)
        let request = try LibreChatConversationImportAPI.importConversations(
            fileData: export,
            filename: "my \"chats\".json",
            boundary: "B"
        )
        #expect(request.method == .post)
        #expect(request.path == "api/convos/import")
        #expect(request.headers["Content-Type"] == "multipart/form-data; boundary=B")
        #expect(request.retryPolicy == .never)
        let body = try #require(request.body.flatMap { String(data: $0, encoding: .utf8) })
        #expect(body == """
        --B\r
        Content-Disposition: form-data; name="file"; filename="my%20%22chats%22.json"\r
        Content-Type: application/json\r
        \r
        [{"title":"Chat"}]\r
        --B--\r

        """)
    }
}
