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
}
