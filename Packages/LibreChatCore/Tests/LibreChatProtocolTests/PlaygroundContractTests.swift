import Foundation
import LibreChatDomain
import Testing
@testable import LibreChatProtocol

struct PlaygroundContractTests {
    @Test func insertBodyMatchesTheServerSchema() throws {
        let change = PlaygroundInsertDTO(
            revision: nil,
            role: .user,
            text: "Hello",
            selection: PlaygroundInsertDTO.Selection(endpoint: "openAI", model: "gpt-4o", spec: nil),
            parentMessageID: MessageID(rawValue: "m1")
        )
        let request = try LibreChatPlaygroundAPI.insert(conversationID: ConversationID(rawValue: "c1"), change: change)
        #expect(request.method == .post)
        #expect(request.pathComponents == ["api", "messages", "playground", "c1"])
        let body = try #require(request.body)
        let json = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
        // `revision` is required even when null; a user turn names no author.
        #expect(json.keys.contains("revision"))
        #expect(json["revision"] is NSNull)
        #expect(json["selection"] == nil)
        #expect(json["action"] as? String == "insert")
        #expect(json["parentMessageId"] as? String == "m1")
        #expect(UUID(uuidString: json["requestId"] as? String ?? "") != nil)

        let state = try JSONDecoder().decode(
            PlaygroundStateDTO.self,
            from: Data(#"{"revision":"r1","reason":"conversation_busy","covered":["m0"]}"#.utf8)
        )
        #expect(state.revision == "r1")
        #expect(PlaygroundRefusal.message(for: state.reason).hasPrefix("Wait for the response"))
    }

    @Test func playgroundIsOfferedOnlyWhenTheDeploymentEnablesIt() throws {
        let enabled = try JSONDecoder().decode(
            StartupConfigDTO.self,
            from: Data(#"{"interface":{"playground":true}}"#.utf8)
        )
        let disabled = try JSONDecoder().decode(StartupConfigDTO.self, from: Data(#"{"interface":{}}"#.utf8))
        let detector = CapabilityDetector()
        #expect(detector.detect(startup: enabled, authenticated: true).capabilities.supportsPlayground == true)
        #expect(detector.detect(startup: disabled, authenticated: true).capabilities.supportsPlayground == false)
        #expect(detector.detect(startup: enabled, authenticated: false).capabilities.supportsPlayground == nil)
    }
}
