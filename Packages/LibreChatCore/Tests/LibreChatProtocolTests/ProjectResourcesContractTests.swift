import Foundation
import LibreChatDomain
import Testing
@testable import LibreChatProtocol

struct ProjectResourcesContractTests {
    @Test func instructionEditsNameTheRevisionTheyWereBasedOn() throws {
        let request = try LibreChatProjectsAPI.update(
            id: ProjectID(rawValue: "p1"),
            input: UpdateChatProjectInput(instructions: "Be brief.", contextRevision: 3)
        )
        let body = try JSONSerialization.jsonObject(with: try #require(request.body)) as? [String: Any]
        #expect(body?["instructions"] as? String == "Be brief.")
        #expect(body?["contextRevision"] as? Int == 3)
        #expect(body?["name"] == nil)

        let conflict = LibreChatProtocolError.generationConflict(
            try JSONDecoder().decode(GenerationConflictDetails.self, from: Data(#"{"code":"CHAT_PROJECT_CONFLICT"}"#.utf8))
        )
        #expect(ChatProjectErrors.isConflict(conflict))
    }

    @Test func listedFilesKeepUnavailableEntriesAndRefusalsReadLikeTheWeb() throws {
        let files = try JSONDecoder().decode([LibreChatProjectFileDTO].self, from: Data("""
        [{"file_id":"f1","filename":"plan.pdf","bytes":2048,"availability":"ready"},
         {"file_id":"f2","availability":"unavailable"}]
        """.utf8)).compactMap { $0.domainModel(defaultAvailable: false) }
        #expect(files.map(\.isAvailable) == [true, false])
        #expect(files[1].filename == nil)

        let limits = ChatProjectLimits(.object([
            "maxFiles": .number(10),
            "files": .object(["fileSizeLimit": .number(5)])
        ]))
        let tooLarge = LibreChatProtocolError.httpStatus(400, message: "Project file too large", retryAfter: nil)
        #expect(ChatProjectErrors.addFileMessage(tooLarge, limits: limits)
            == "This file is larger than the 5 MB allowed for project files.")
        let full = LibreChatProtocolError.httpStatus(409, message: "Project file limit reached", retryAfter: nil)
        #expect(ChatProjectErrors.addFileMessage(full, limits: limits) == "This project can use up to 10 reference files.")
    }

    @Test func aDeviceUploadIsCheckedAgainstTheProjectLimitsAndSentAsAFileSearchFile() throws {
        let limits = ChatProjectLimits(.object(["files": .object([
            "fileSizeLimit": .number(1),
            "supportedMimeTypes": .array([.string("^application/pdf$"), .string("^text/")]),
        ])]))
        #expect(limits.refusal(byteCount: 2_000_000, mimeType: "application/pdf")
            == "This file is larger than the 1 MB allowed for project files.")
        #expect(limits.refusal(byteCount: 10, mimeType: "image/png") == "This file type cannot be added to a project.")
        #expect(limits.refusal(byteCount: 10, mimeType: "text/plain") == nil)

        let directory = FileManager.default.temporaryDirectory
        let source = directory.appending(path: "project-upload-test.txt")
        let body = directory.appending(path: "project-upload-test.body")
        try Data("hello".utf8).write(to: source)
        defer {
            try? FileManager.default.removeItem(at: source)
            try? FileManager.default.removeItem(at: body)
        }
        try LibreChatProjectUpload.writeBody(
            from: source, filename: "notes.txt", mimeType: "text/plain", fileID: "f1", boundary: "B", to: body
        )
        let text = try String(contentsOf: body, encoding: .utf8)
        #expect(text.contains("name=\"tool_resource\"\r\n\r\nfile_search\r\n"))
        #expect(text.contains("name=\"endpoint\"\r\n\r\nagents\r\n"))
        #expect(text.hasSuffix("hello\r\n--B--\r\n"))

        let file = try JSONDecoder().decode(LibreChatFileDTO.self, from: Data(
            #"{"file_id":"f1","embedded":true,"context":"message_attachment"}"#.utf8
        ))
        #expect(LibreChatProjectUpload.isSearchable(file))
        var unembedded = file
        unembedded.embedded = false
        #expect(!LibreChatProjectUpload.isSearchable(unembedded))
    }
}
