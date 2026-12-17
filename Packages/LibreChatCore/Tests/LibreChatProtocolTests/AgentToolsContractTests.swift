import Foundation
import LibreChatDomain
import Testing
@testable import LibreChatProtocol

struct AgentToolsContractTests {
    @Test func agentUploadIsLinkedInsteadOfBecomingAMessageAttachment() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let body = file.appendingPathExtension("body")
        defer {
            try? FileManager.default.removeItem(at: file)
            try? FileManager.default.removeItem(at: body)
        }
        try Data("sample".utf8).write(to: file)
        try LibreChatProjectUpload.writeBody(
            from: file, filename: "readme.txt", mimeType: "text/plain", fileID: "temp", boundary: "test",
            to: body, agent: (AgentID(rawValue: "agent_1"), .context)
        )
        let text = try String(contentsOf: body, encoding: .utf8)
        #expect(text.contains("name=\"agent_id\"\r\n\r\nagent_1\r\n"))
        #expect(text.contains("name=\"tool_resource\"\r\n\r\ncontext\r\n"))
        #expect(!text.contains("message_file"))
    }

    @Test func fileReadbackPreservesDirtyToolsAndScopesRemoval() throws {
        let agent = try JSONDecoder().decode(JSONValue.self, from: Data(#"""
        {"id":"agent_1","tools":["new"],"tool_resources":{"file_search":{"file_ids":["a"]}}}
        """#.utf8))
        let file = try JSONDecoder().decode(LibreChatFileDTO.self, from: Data(#"""
        {"file_id":"a","filename":"guide.txt","filepath":"/guide.txt"}
        """#.utf8))
        let list = try AgentFileList(agentID: AgentID(rawValue: "agent_1"), agent: agent, records: [file],
                                     capabilities: [], endpoints: .object([:]), policy: FileConfigurationDTO())
        #expect(list.enabled.isEmpty)
        let selection = AgentToolSelection(tools: ["pending"]).rebasingFileChanges(
            from: AgentToolSelection(tools: ["old"]), onto: list.tools
        )
        #expect(selection.resolvedTools == ["new", "pending", "file_search"])
        #expect(throws: LibreChatProtocolError.self) { try list.remove(file, from: .context) }
        let request = try list.remove(file, from: .search)
        let data = try #require(request.body)
        let fields = try JSONDecoder().decode(JSONValue.self, from: data).objectValue
        #expect(fields?["agent_id"] == .string("agent_1"))
        #expect(fields?["tool_resource"] == .string("file_search"))
        #expect(request.retryPolicy == .never)
    }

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

    @Test func removingAMCPServerPreservesOtherServersPluginsAndActions() {
        let keys = AgentMCPToolSet(names: ["docs", "my mcp docs", "search"], pluginKeys: ["search"])
        var selection = AgentToolSelection(tools: [
            "lookup_mcp_docs", "mcp_docs", "get_mcp_my_mcp_docs", "search", "get_action_docs"
        ])
        keys.set("docs", tools: [], enabled: false, in: &selection)
        #expect(selection.tools == ["get_mcp_my_mcp_docs", "search", "get_action_docs"])
        #expect(!keys.contains("search", in: selection))
        #expect(keys.contains("my mcp docs", in: selection))
    }

    @Test func wildcardBecomesExplicitWhenOneToolIsDisabled() {
        let keys = AgentMCPToolSet(names: ["docs"])
        var selection = AgentToolSelection(tools: [])
        keys.set("docs", tools: [], enabled: true, in: &selection)
        #expect(selection.tools == ["sys__server__sys_mcp_docs", "sys__all__sys_mcp_docs"])
        keys.setTool("read_mcp_docs", on: "docs", tools: ["read_mcp_docs", "list_mcp_docs"], enabled: false, in: &selection)
        #expect(selection.tools == ["sys__server__sys_mcp_docs", "list_mcp_docs"])
        keys.setTool("list_mcp_docs", on: "docs", tools: ["list_mcp_docs"], enabled: false, in: &selection)
        #expect(keys.contains("docs", in: selection))
        #expect(selection.tools == ["sys__server__sys_mcp_docs"])
    }

    @Test func normalizedWildcardAndActionLikeServerNamesUseTheSameOwner() {
        let keys = AgentMCPToolSet(names: ["my docs_action_prod"])
        let server = "my docs_action_prod"
        let key = "read_mcp_my_docs_action_prod"
        var selection = AgentToolSelection(tools: ["sys__all__sys_mcp_my_docs_action_prod"])
        #expect(keys.includes(key, on: server, in: selection))
        keys.setTool(key, on: server, tools: [key], enabled: false, in: &selection)
        #expect(selection.tools == ["sys__server__sys_mcp_my docs_action_prod"])
        selection = selection.rebasingActions(onto: [], servers: keys)
        #expect(keys.contains(server, in: selection))
        keys.set(server, tools: [], enabled: false, in: &selection)
        #expect(selection.tools.isEmpty)
    }

    @Test func requestScopedServersRequireConfigurationAndAuthorization() throws {
        var config = LibreChatMCPServerDTO()
        config.requestScoped = true
        var state = LibreChatMCPConnectionStatusDTO(authorizationState: "authorized")
        let tools: JSONValue = .object(["servers": .object(["docs": .object(["tools": .array([])])])])
        func group(_ status: LibreChatMCPConnectionStatusDTO, catalog: JSONValue) throws -> AgentMCPGroup? {
            try AgentMCPGroup.groups(
                servers: LibreChatMCPServersDTO(servers: ["docs": config]),
                statuses: LibreChatMCPConnectionStatusesDTO(success: true, connectionStatus: ["docs": status]),
                catalog: catalog
            ).first
        }
        let ready = try group(state, catalog: tools)
        #expect(ready?.ready == true)
        let missing = try group(state, catalog: .object(["servers": .object([:])]))
        #expect(missing?.ready == false)
        state.configurationState = "needs_configuration"
        let locked = try group(state, catalog: tools)
        #expect(locked?.ready == false)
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
