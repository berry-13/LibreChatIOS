import Foundation
import LibreChatDomain
import Testing
@testable import LibreChatProtocol

struct MCPConnectionsContractTests {
    @Test func aReinitializeResponseBecomesTheNextStepTheWebTakes() throws {
        func outcome(_ json: String) throws -> MCPConnectOutcome {
            let dto = try JSONDecoder().decode(LibreChatMCPReinitializeResponseDTO.self, from: Data(json.utf8))
            return LibreChatMCPMapper.connectOutcome(dto, serverName: "docs")
        }
        #expect(try outcome(#"{"success":true,"oauthRequired":true,"oauthUrl":"https://idp.example/authorize?x=1","flowId":"f"}"#)
            == .authorize(URL(string: "https://idp.example/authorize?x=1")!))
        #expect(try outcome(#"{"success":true}"#) == .connected)
        #expect(try outcome(#"{"success":true,"connectionDeferred":true}"#) == .deferred)
        #expect(try outcome(#"{"success":true,"oauthRequired":true,"oauthUrl":"javascript:alert(1)"}"#)
            == .failed("Failed to initialize MCP server."))
        #expect(try outcome(#"{"success":false,"failureReason":"missing_custom_user_vars","missingUserVars":["API_KEY"]}"#)
            == .failed("MCP server 'docs' requires variables [API_KEY] which are not set."))
    }

    @Test func savingVariablesSendsOnlyFilledUserKeysAndRevokeSendsNone() throws {
        let save = try LibreChatMCPAPI.updateVariables(
            MCPServerName(rawValue: "docs"),
            values: ["API_KEY": "k", "USER": "", "LIBRECHAT_USER_ID": "x"]
        )
        let body = try JSONSerialization.jsonObject(with: try #require(save.body)) as? [String: Any]
        #expect(body?["pluginKey"] as? String == "mcp_docs")
        #expect(body?["action"] as? String == "install")
        #expect(body?["auth"] as? [String: String] == ["API_KEY": "k"])

        let revoke = try LibreChatMCPAPI.updateVariables(MCPServerName(rawValue: "docs"), values: nil)
        let revokeBody = try JSONSerialization.jsonObject(with: try #require(revoke.body)) as? [String: Any]
        #expect(revokeBody?["action"] as? String == "uninstall")
        #expect((revokeBody?["auth"] as? [String: String])?.isEmpty == true)
    }

    @Test func listAndStatusMapOnlySafePresentationMetadata() throws {
        let servers = try JSONDecoder().decode(
            LibreChatMCPServersDTO.self,
            from: Data(
                #"{"research":{"title":"  Research  ","description":"  Search approved sources  ","type":"streamable-http","source":"yaml","requiresOAuth":true,"url":"https://internal.example/mcp","oauth":{"client_secret":"never"},"headers":{"Authorization":"never"},"future":{"x":1}},"agent-only":{"type":"stdio","source":"plugin","consumeOnly":true,"inspectionFailed":true}," bad ":{"title":"Dropped"}}"#.utf8
            )
        )
        let statuses = try JSONDecoder().decode(
            LibreChatMCPConnectionStatusesDTO.self,
            from: Data(
                #"{"success":true,"connectionStatus":{"research":{"connectionState":"connected","requiresOAuth":true,"authorizationState":"authorized","error":"not exposed"},"agent-only":{"connectionState":"error","requiresOAuth":false,"authorizationState":"not_required"},"foreign":{"connectionState":"connected"}},"oauthTimeout":120000,"future":true}"#.utf8
            )
        )

        let catalog = try LibreChatMCPMapper.catalog(
            servers: servers,
            statuses: statuses,
            fetchedAt: Date(timeIntervalSince1970: 1)
        )

        #expect(catalog.connections.map(\.name.rawValue) == ["agent-only", "research"])
        let research = try #require(catalog.connections.last)
        #expect(research.title == "Research")
        #expect(research.description == "Search approved sources")
        #expect(research.transport == .streamableHTTP)
        #expect(research.source == .serverConfiguration)
        #expect(research.connectionState == .connected)
        #expect(research.authorizationState == .authorized)
        #expect(research.requiresOAuth)
        #expect(!research.isAgentOnly)

        let agentOnly = try #require(catalog.connections.first)
        #expect(agentOnly.transport == .localProcess)
        #expect(agentOnly.source == .organization)
        #expect(agentOnly.connectionState == .error)
        #expect(agentOnly.authorizationState == .notRequired)
        #expect(agentOnly.isAgentOnly)
        #expect(agentOnly.inspectionFailed)
    }

    @Test func unknownEvolvingStatesRemainVisibleWithoutBecomingAuthorized() throws {
        let servers = LibreChatMCPServersDTO(servers: [
            "future": LibreChatMCPServerDTO(
                title: "Future",
                type: "quantum",
                source: "future-source",
                requiresOAuth: true
            )
        ])
        let statuses = LibreChatMCPConnectionStatusesDTO(
            success: true,
            connectionStatus: [
                "future": LibreChatMCPConnectionStatusDTO(
                    connectionState: "future-state",
                    authorizationState: "future-auth"
                )
            ]
        )

        let connection = try #require(
            LibreChatMCPMapper.catalog(servers: servers, statuses: statuses).connections.first
        )
        #expect(connection.transport == .unknown("quantum"))
        #expect(connection.source == .unknown("future-source"))
        #expect(connection.connectionState == .unknown("future-state"))
        #expect(connection.authorizationState == .unknown("future-auth"))
        #expect(connection.requiresOAuth)
    }

    @Test func statusEnvelopeMustBeAuthoritativelySuccessful() {
        #expect(throws: LibreChatProtocolError.invalidResponse) {
            try LibreChatMCPMapper.catalog(
                servers: LibreChatMCPServersDTO(),
                statuses: LibreChatMCPConnectionStatusesDTO(success: false)
            )
        }
        #expect(throws: LibreChatProtocolError.invalidResponse) {
            try LibreChatMCPMapper.catalog(
                servers: LibreChatMCPServersDTO(),
                statuses: LibreChatMCPConnectionStatusesDTO(success: nil)
            )
        }
    }

    @Test func factoriesUseExactBearerReadOnlyRoutes() {
        let servers = LibreChatMCPAPI.servers()
        #expect(servers.method == .get)
        #expect(servers.path == "api/mcp/servers")
        #expect(servers.authorization == .bearer)
        #expect(servers.retryPolicy == .idempotent(maximumAttempts: 2))

        let status = LibreChatMCPAPI.connectionStatuses()
        #expect(status.method == .get)
        #expect(status.path == "api/mcp/connection/status")
        #expect(status.authorization == .bearer)
        #expect(status.retryPolicy == .idempotent(maximumAttempts: 2))
    }

    @Test func rolePermissionRequiresExplicitUseAndPreservesOtherBits() throws {
        let role = try JSONDecoder().decode(
            LibreChatRoleDTO.self,
            from: Data(
                #"{"permissions":{"MCP_SERVERS":{"USE":true,"CREATE":false,"SHARE":true,"SHARE_PUBLIC":false,"CONFIGURE_OBO":true}}}"#.utf8
            )
        )
        let permissions = role.mcpPermissions
        #expect(permissions.use)
        #expect(!permissions.create)
        #expect(permissions.share)
        #expect(!permissions.sharePublicly)
        #expect(permissions.configureOnBehalfOf)

        let mapped = LibreChatRoleCapabilityMapper.applying(
            role,
            to: ServerCapabilities(supportsMCP: true)
        )
        #expect(mapped.mcpPermissions == permissions)

        let missing = try JSONDecoder().decode(
            LibreChatRoleDTO.self,
            from: Data(#"{"permissions":{}}"#.utf8)
        )
        #expect(missing.mcpPermissions == MCPPermissions())
    }

    @Test func theServerFormSendsWhatTheWebSendsAndNeverReadsSecretsBack() throws {
        var draft = MCPServerDraft()
        draft.title = "Docs"
        draft.url = "mcp.example.com/mcp"
        draft.authKind = .oauth
        draft.oauthClientID = "client"
        draft.tokenExchange = .basicAuthHeader
        let request = try LibreChatMCPAPI.createServer(draft)
        let body = try JSONSerialization.jsonObject(with: try #require(request.body)) as? [String: Any]
        let config = try #require(body?["config"] as? [String: Any])
        #expect(config["url"] as? String == "https://mcp.example.com/mcp")
        #expect(config["type"] as? String == "streamable-http")
        #expect(config["oauth"] as? [String: String]
            == ["client_id": "client", "token_exchange_method": "basic_auth_header"])
        #expect(config["apiKey"] == nil && config["description"] == nil)

        let stored = try JSONDecoder().decode(LibreChatMCPServerDTO.self, from: Data(#"""
        {"title":"Docs","type":"sse","url":"https://mcp.example.com","dbId":"d1",
         "apiKey":{"source":"admin","authorization_type":"custom","custom_header":"X-Key"}}
        """#.utf8))
        let edit = LibreChatMCPServerForm.draft(stored)
        #expect(edit.authKind == .apiKey && edit.keyAuthorization == .custom && edit.customHeader == "X-Key")
        #expect(edit.transport == .serverSentEvents && edit.apiKey.isEmpty)
        var keepKey = edit
        keepKey.title = "Docs 2"
        let update = try LibreChatMCPAPI.updateServer(MCPServerName(rawValue: "docs"), draft: keepKey)
        let apiKey = try JSONSerialization.jsonObject(with: try #require(update.body)) as? [String: Any]
        #expect((apiKey?["config"] as? [String: Any])?["apiKey"] as? [String: String]
            == ["source": "admin", "authorization_type": "custom", "custom_header": "X-Key"])

        let catalog = try LibreChatMCPMapper.catalog(
            servers: LibreChatMCPServersDTO(servers: ["docs": stored, "yaml": LibreChatMCPServerDTO(title: "Yaml")]),
            statuses: LibreChatMCPConnectionStatusesDTO(success: true),
            permissions: ["d1": 7]
        )
        #expect(catalog.connections.map(\.canEdit) == [true, false])
        #expect(LibreChatMCPServerForm.errorMessage(LibreChatProtocolError.httpStatus(
            400, message: "Failed to connect to MCP server \"temp\"", retryAfter: nil
        ))?.hasPrefix("Connection attempt to the provided MCP server failed") == true)
    }

    @Test func editingAServerKeepsItsSupportContact() throws {
        let server = try JSONDecoder().decode(LibreChatMCPServerDTO.self, from: Data(#"""
        {"title":"Docs","url":"https://mcp.example.com",
         "support_contact":{"name":"Ada","email":"ada@example.com"}}
        """#.utf8))
        let written = LibreChatMCPServerForm.config(LibreChatMCPServerForm.draft(server))
        #expect(written.support_contact == server.support_contact)
    }
}
