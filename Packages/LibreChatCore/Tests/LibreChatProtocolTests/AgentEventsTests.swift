import Foundation
import Testing
@testable import LibreChatProtocol

struct AgentEventsTests {
    @Test func eventAccessIsIndependentOfSchedules() throws {
        let decoder = JSONDecoder()
        let role = try decoder.decode(LibreChatRoleDTO.self, from: Data(#"{"permissions":{"AGENT_EVENTS":{"USE":true,"CREATE":true}}}"#.utf8))
        let config = try decoder.decode(StartupConfigDTO.self, from: Data(#"{"agentEventsEnabled":true}"#.utf8))
        #expect(AgentEventsAPI.available(config: config, role: role))
        #expect(role.permissions?.agentEvents?.create == true)
        #expect(!AgentEventsAPI.available(config: config, role: LibreChatRoleDTO()))
        var blocked = config
        blocked.automationsUnavailable = "clustered"
        #expect(!AgentEventsAPI.available(config: blocked, role: role))
    }

    @Test func activityRetainsOpaqueCursorAndChat() throws {
        let data = Data(#"""
        {"activity":[{"id":"a","type":"issue","receivedAt":"2026-12-01T10:00:00Z","outcome":"queued",
         "run":{"status":"completed","conversationId":"c"}}],"next":"a+b/c="}
        """#.utf8)
        let page = try JSONDecoder().decode(AgentEventPage.self, from: data)
        #expect(page.activity.first?.run?.conversationId == "c")
        #expect(AgentEventsAPI.activity(before: page.next).queryItems.first?.value == "a+b/c=")
    }
}
