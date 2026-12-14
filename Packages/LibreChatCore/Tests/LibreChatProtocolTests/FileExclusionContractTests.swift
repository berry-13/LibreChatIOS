import Foundation
import LibreChatDomain
import Testing
@testable import LibreChatProtocol

struct FileExclusionContractTests {
    @Test func exclusionRoutesMatchTheWeb() throws {
        let id = ConversationID(rawValue: "c/1")
        let read = LibreChatFileExclusionAPI.read(conversationID: id)
        #expect(read.method == .get)
        #expect(read.pathComponents == ["api", "convos", "c/1", "files", "exclusion"])

        let set = try LibreChatFileExclusionAPI.set(conversationID: id, fileIDs: ["f1"], excluded: true)
        #expect(set.method == .post)
        #expect(set.pathComponents == read.pathComponents)
        let body = try #require(set.body)
        let json = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
        #expect(json["fileIds"] as? [String] == ["f1"])
        #expect(json["excluded"] as? Bool == true)

        let stored = try JSONDecoder().decode(FileExclusionDTO.self, from: Data(#"{"excludedFiles":["f1"]}"#.utf8))
        #expect(stored.excludedFiles == ["f1"])
    }

    @Test func rowsListEachFileOnceNewestFirst() {
        let conversation = ConversationID(rawValue: "c1")
        let older = ChatMessage(
            id: MessageID(rawValue: "m1"),
            conversationID: conversation,
            content: [.file(UploadedFile(id: "a", filename: "notes.txt", source: "text"))],
            author: .user
        )
        let newer = ChatMessage(
            id: MessageID(rawValue: "m2"),
            conversationID: conversation,
            content: [
                .file(UploadedFile(id: "b", filename: "chart.png", mimeType: "image/png", context: "execute_code")),
                .file(UploadedFile(id: "a", filename: "notes.txt", source: "text")),
            ],
            author: .user
        )
        let rows = ChatFileRow.collect([older, newer])
        #expect(rows.map(\.id) == ["b", "a"])
        #expect(rows[0].code && rows[0].made && rows[0].delivery == .viaTools)
        #expect(rows[1].delivery == .text)
    }
}
