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

    @Test func capabilitiesFollowTheDeploymentRoleAndAgentFiles() throws {
        let endpoints = JSONValue.object(["agents": .object([
            "capabilities": .array(["execute_code", "web_search", "artifacts", "file_search"].map(JSONValue.string)),
        ])])
        let role = JSONValue.object(["permissions": .object([
            "RUN_CODE": .object(["USE": .bool(true)]),
            "WEB_SEARCH": .object(["USE": .bool(false)]),
            "FILE_SEARCH": .object(["USE": .bool(true)]),
        ])])
        #expect(LibreChatAgentTools.availableCapabilities(endpoints: endpoints, role: role)
            == [.executeCode, .artifacts, .fileSearch])
        #expect(LibreChatAgentTools.availableCapabilities(endpoints: endpoints, role: nil) == [.artifacts])

        var selection = LibreChatAgentTools.selection(fromAgent: .object([
            "tools": .array(["web_search"].map(JSONValue.string)),
            "tool_resources": .object(["file_search": .object(["file_ids": .array([.string("f1")])])]),
        ]))
        #expect(selection.isEnabled(.fileSearch))
        selection.set(.fileSearch, enabled: false)
        #expect(selection.isEnabled(.fileSearch))
        selection.set(.artifacts, enabled: true)
        selection.set(.webSearch, enabled: false)
        let request = try LibreChatAgentToolsAPI.updateTools(
            agentID: AgentID(rawValue: "agent_1"),
            tools: selection.resolvedTools,
            artifacts: selection.artifacts
        )
        let data = try #require(request.body)
        #expect(try JSONDecoder().decode(JSONValue.self, from: data)
            == .object(["tools": .array([.string("file_search")]), "artifacts": .string("default")]))
    }

    @Test func toolFavoritesRoundTripTheWebsItemKeys() {
        let favorites = LibreChatAgentTools.toolFavorites(from: .array([
            .object(["itemType": .string("tool"), "itemId": .string("wolfram")]),
            .object(["itemType": .string("builtin"), "itemId": .string("web_search")]),
            .object(["itemType": .string("action"), "itemId": .string("a1")]),
        ]))
        #expect(favorites == [
            ToolFavorite(kind: .tool, itemID: "wolfram"),
            ToolFavorite(kind: .builtin, itemID: "web_search"),
        ])
        let add = LibreChatAgentToolsAPI.setToolFavorite(ToolFavorite(kind: .tool, itemID: "wolfram"), isFavorite: true)
        #expect(add.method == .put)
        #expect(add.path == "api/user/settings/favorites/tools/tool/wolfram")
        #expect(LibreChatAgentToolsAPI.setToolFavorite(ToolFavorite(kind: .builtin, itemID: "web_search"), isFavorite: false)
            .method == .delete)
    }
}
