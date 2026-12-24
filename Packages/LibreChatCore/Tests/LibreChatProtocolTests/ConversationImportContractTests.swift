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

    @Test func backgroundImportsSendArchivesAndReadTheJob() throws {
        let inspect = try LibreChatConversationImportAPI.inspect(
            fileData: Data("PK".utf8), filename: "export.zip", boundary: "B"
        )
        #expect(inspect.path == "api/convos/import/jobs")
        #expect(inspect.retryPolicy == .never)
        let body = try #require(inspect.body.flatMap { String(data: $0, encoding: .utf8) })
        #expect(body.contains("Content-Type: application/zip"))

        let confirm = try LibreChatConversationImportAPI.update(jobID: "j1", action: "confirm")
        #expect(confirm.pathComponents == ["api", "convos", "import", "jobs", "j1"])
        #expect(confirm.body == Data(#"{"action":"confirm"}"#.utf8))

        let status = try JSONDecoder().decode(ConversationImportStatus.self, from: Data(
            #"{"job":{"id":"j1","state":"failed","total":3,"imported":1,"skipped":0,"error":"limit"}}"#.utf8
        ))
        #expect(status.job?.isFinished == true)
        #expect(status.job?.failureText == "The export exceeds the import limits.")
        #expect(try JSONDecoder().decode(ConversationImportStatus.self, from: Data(#"{"job":null}"#.utf8)).job == nil)
    }
}
