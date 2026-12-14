import Foundation
import LibreChatDomain
import Testing
@testable import LibreChatProtocol

struct SkillAuthoringContractTests {
    private let stored = try! JSONDecoder().decode(LibreChatSkillDTO.self, from: Data("""
    {"_id":"s1","name":"brand","description":"Brand rules","body":"# Body","category":"design",
     "frontmatter":{"name":"brand","description":"Brand rules","license":"MIT"},
     "userInvocable":true,"version":3,"source":"inline","alwaysApply":false}
    """.utf8))

    @Test func anUpdateSendsOnlyWhatChangedAgainstTheOpenedVersion() throws {
        var draft = SkillDraft(skill: stored)
        draft.name = "brand-voice"
        draft.category = ""
        #expect(draft.payload(updating: stored) == [
            "name": .string("brand-voice"),
            "description": .string("Brand rules"),
            "category": .string("")
        ])

        draft.mode = .manual
        let payload = draft.payload(updating: stored)
        #expect(payload["frontmatter"] == .object([
            "license": .string("MIT"),
            "user-invocable": .bool(true),
            "disable-model-invocation": .bool(true)
        ]))
        #expect(payload["alwaysApply"] == .bool(false))
        #expect(payload["body"] == nil)

        let request = try LibreChatSkillAuthoringAPI.update(id: SkillID(rawValue: "s1"), expectedVersion: 3, payload: payload)
        #expect(request.method == .patch)
        #expect(request.pathComponents == ["api", "skills", "s1"])
        let requestBody = try #require(request.body)
        let body = try #require(JSONSerialization.jsonObject(with: requestBody) as? [String: Any])
        #expect(body["expectedVersion"] as? Int == 3)
    }

    @Test func aNewSkillIsValidatedAndSentWhole() throws {
        var draft = SkillDraft(name: "Brand Rules", description: "Use it")
        #expect(draft.validationMessage == "Use lowercase letters, digits, and dashes only (kebab-case)")
        draft.name = "brand-rules"
        #expect(draft.validationMessage == nil)
        let payload = draft.payload()
        #expect(payload["body"] == .string(SkillDraft.defaultBody))
        #expect(payload["alwaysApply"] == .bool(false))
        #expect(payload["category"] == nil)
        #expect(try LibreChatSkillAuthoringAPI.create(draft).method == .post)
    }
}
