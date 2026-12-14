import Foundation
import LibreChatDomain
import Testing
@testable import LibreChatProtocol

struct AgentToolsContractTests {
    @Test func theCatalogMarksToolsThatNeedTheUsersCredentials() throws {
        let catalog = try JSONDecoder().decode(JSONValue.self, from: Data(#"""
        [
          {"name":"Wolfram","pluginKey":"wolfram","description":"Math","icon":"/assets/wolfram.png",
           "authConfig":[{"authField":"WOLFRAM_APP_ID","label":"App ID","description":"From Wolfram"}]},
          {"name":"DALL-E","pluginKey":"dalle","authConfig":[{"authField":"KEY","label":"Key"}],"authenticated":true},
          {"name":"Calculator","pluginKey":"calculator"},
          {"name":"Duplicate","pluginKey":"calculator"},
          {"name":"No key"}
        ]
        """#.utf8))

        let plugins = LibreChatAgentTools.plugins(from: catalog, baseURL: URL(string: "https://chat.example.com"))
        #expect(plugins.map(\.key) == ["wolfram", "dalle", "calculator"])
        #expect(plugins.map(\.needsSetup) == [true, false, false])
        #expect(plugins[0].iconURL?.absoluteString == "https://chat.example.com/assets/wolfram.png")
        #expect(plugins[0].authFields == [AgentToolAuthField(key: "WOLFRAM_APP_ID", label: "App ID", detail: "From Wolfram")])
    }

    @Test func savingSendsTheWholeToolListAndCredentialsAsTheWebDoes() throws {
        var selection = AgentToolSelection(tools: ["execute_code", "lookup_mcp_docs", "wolfram"])
        selection.remove("wolfram")
        selection.add("calculator")
        selection.add("calculator")

        let update = try LibreChatAgentToolsAPI.updateTools(agentID: AgentID(rawValue: "agent_1"), tools: selection.tools)
        #expect(update.method == .patch)
        #expect(update.path == "api/agents/agent_1")
        let updateData = try #require(update.body)
        let body = try JSONDecoder().decode(JSONValue.self, from: updateData)
        #expect(body == .object(["tools": .array(["execute_code", "lookup_mcp_docs", "calculator"].map(JSONValue.string))]))

        let install = try LibreChatAgentToolsAPI.saveCredentials(pluginKey: "wolfram", values: ["WOLFRAM_APP_ID": "abc"])
        #expect(install.path == "api/user/plugins")
        let installData = try #require(install.body)
        let installBody = try JSONDecoder().decode(JSONValue.self, from: installData)
        #expect(installBody == .object([
            "pluginKey": .string("wolfram"),
            "action": .string("install"),
            "auth": .object(["WOLFRAM_APP_ID": .string("abc")]),
            "isEntityTool": .bool(true),
        ]))
    }
}
