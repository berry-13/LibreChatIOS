import Foundation
import Testing
@testable import LibreChatProtocol

/// The web's background switch for a saved action, as it writes `tool_options`.
struct AgentActionBackgroundTests {
    @Test func theSwitchCoversTheActionsOperationsAndTheirRuntimeAlias() throws {
        let spec = #"{"openapi":"3.0.0","info":{"title":"Weather","version":"1"},"servers":[{"url":"https://api.example.com"}],"paths":{"/weather":{"get":{"operationId":"getWeather","summary":"Weather"}}}}"#
        let action = AgentAction(id: "act1", agentID: "agent_a", metadata: ["domain": .string("api.example.com"), "raw_spec": .string(spec)], endpointCount: 1)
        let tool = "getWeather_action_api---example---com"
        let ids = AgentActionBackground.toolIds(
            for: action,
            agentActions: ["api---example---com_action_act1"],
            agentTools: [tool, "web_search"]
        )
        #expect(ids == [tool])

        let unrelated: [String: JSONValue] = ["web_search": .object(["defer_loading": .bool(true)])]
        let on = AgentActionBackground.setting(true, for: ids, in: unrelated)
        #expect(AgentActionBackground.isEnabled(ids, options: on))
        // The runtime reads the collapsed domain, so both spellings carry the flag.
        #expect(on["getWeather_action_api_example_com"]?.objectValue?["run_in_background"] == .bool(true))

        let off = AgentActionBackground.setting(false, for: ids, in: on)
        #expect(!AgentActionBackground.isEnabled(ids, options: off))
        #expect(off == unrelated)
    }
}
