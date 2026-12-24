import Foundation
import LibreChatDomain
import Testing
@testable import LibreChatProtocol

struct SkillFilesContractTests {
    @Test func filesTravelAsTheWebSendsThem() throws {
        let id = SkillID(rawValue: "s1")
        let read = try LibreChatSkillFilesAPI.content(skillID: id, relativePath: "references/guide.md")
        #expect(read.pathComponents == ["api", "skills", "s1", "files", "references", "guide.md"])
        #expect(throws: (any Error).self) { try LibreChatSkillFilesAPI.content(skillID: id, relativePath: "../secret") }

        // A new file posts to the collection; a replacement names its path and revision.
        let added = try LibreChatSkillFilesAPI.upload(
            skillID: id, relativePath: "notes.txt", data: Data("hi".utf8), mimeType: "text/plain", boundary: "B"
        )
        #expect(added.pathComponents == ["api", "skills", "s1", "files"])
        let replaced = try LibreChatSkillFilesAPI.upload(
            skillID: id, relativePath: "references/guide.md", data: Data("new".utf8),
            mimeType: "text/markdown", expectedFileID: "rev-1", boundary: "B"
        )
        #expect(replaced.method == .post)
        #expect(replaced.pathComponents == read.pathComponents)
        let body = String(decoding: try #require(replaced.body), as: UTF8.self)
        #expect(body.contains("name=\"relativePath\"\r\n\r\nreferences/guide.md\r\n"))
        #expect(body.contains("name=\"expectedFileId\"\r\n\r\nrev-1\r\n"))
        #expect(body.contains("name=\"file\"; filename=\"guide.md\""))

        let imported = try LibreChatSkillFilesAPI.importSkill(data: Data("# x".utf8), filename: "brand.md", boundary: "B")
        #expect(imported.pathComponents == ["api", "skills", "import"])
        #expect(String(decoding: try #require(imported.body), as: UTF8.self).contains("Content-Type: text/markdown"))
    }

    @Test func gitHubInstallsSendThePickedSkillBack() throws {
        let request = try LibreChatSkillFilesAPI.installFromGitHub(
            source: "owner/repo", selection: .init(commit: "abc", path: "one")
        )
        #expect(request.path == "api/skills/import/github")
        #expect(request.retryPolicy == .never)
        let body = try #require(request.body.flatMap { try? JSONDecoder().decode(JSONValue.self, from: $0) })
        #expect(body["selection"]?["path"]?.stringValue == "one")
        let answer = try JSONDecoder().decode(SkillRepositoryChoices.self, from: Data(
            #"{"commit":"abc","choices":[{"name":"first","path":"one"}]}"#.utf8
        ))
        #expect(answer.choices?.first?.path == "one")
    }
}
