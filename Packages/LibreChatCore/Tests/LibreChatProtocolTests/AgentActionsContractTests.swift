import Foundation
import LibreChatDomain
import Testing
@testable import LibreChatProtocol

/// Expected values are the output of the web's `validateAndParseOpenAPISpec`
/// and `openapiToFunction(...).toObjectTool()` on the same input.
struct AgentActionsContractTests {
    @Test func aYAMLSpecBecomesTheSameToolsAsOnTheWeb() throws {
        let validation = LibreChatAgentActions.validate("""
        openapi: 3.0.0
        servers:
          - url: https://api.example.com/v1
        paths:
          /items/{id}:
            parameters:
              - $ref: '#/components/parameters/ItemId'
              - name: session
                in: cookie
                schema: {type: string}
            put:
              operationId: updateItem
              x-strict: true
              parameters:
                - name: id
                  in: query
                  description: Shadow id
                  schema: {type: string}
              requestBody:
                content:
                  application/json:
                    schema:
                      allOf:
                        - $ref: '#/components/schemas/Base'
                        - type: object
                          additionalProperties: false
                          required: [note, ghost]
                          properties:
                            note: {type: string, example: 2024-01-02}
              responses:
                '200':
                  content:
                    application/json:
                      schema: {$ref: '#/components/schemas/Missing'}
            get:
              summary: Read an item
              responses: {}
        components:
          parameters:
            ItemId: {name: id, in: path, required: true, schema: {type: integer}}
          schemas:
            Base:
              type: object
              required: [id]
              properties:
                id: {type: string, description: Body id}
                count: {type: integer, default: 0x1F}
        """)
        #expect(validation.status)
        #expect(validation.message == "In context=('paths', '/items/{id}', 'put', '200', 'response', 'content', 'application/json', 'schema'), reference to unknown component Missing; using empty schema")
        let spec = try #require(validation.spec)

        let functions = try LibreChatAgentActions.functions(from: spec)
        let tools = OpenAPIValue.array(functions.tools).jsonText
        #expect(tools == #"[{"type":"function","function":{"name":"updateItem","description":"","parameters":{"type":"object","properties":{"ghost":{},"path_id":{"type":"integer","description":"Request location: path (id)."},"session":{"type":"string"},"query_id":{"type":"string","description":"Shadow id Request location: query (id)."},"id":{"type":"string","description":"Body id Request location: body (id)."},"count":{"type":"integer","default":31},"note":{"type":"string","example":"2024-01-02T00:00:00.000Z"}},"required":["ghost","path_id","id","note"],"additionalProperties":false},"strict":true}},{"type":"function","function":{"name":"get_itemsid","description":"Read an item","parameters":{"type":"object","properties":{"id":{"type":"integer"},"session":{"type":"string"}},"required":["id"]}}}]"#)
        #expect(functions.operations.map { [$0.name, $0.method, $0.path, $0.domain] } == [
            ["updateItem", "put", "/items/{id}", "https://api.example.com/v1"],
            ["get_itemsid", "get", "/items/{id}", "https://api.example.com/v1"],
        ])
    }

    @Test func yamlAliasesLargeIntegersAndEquivalentKeysMatchTheWeb() throws {
        let validation = LibreChatAgentActions.validate(#"""
        servers: [{url: "https://x.dev"}]
        paths:
          /a:
            post:
              operationId: a
              requestBody:
                content:
                  application/json:
                    schema:
                      allOf:
                        - &base {properties: {x: {type: string, default: 1000000000000000100}}}
                        - *base
                        - properties: {"caf\u00e9": {type: string}, "cafe\u0301": {type: number}}
        """#)
        let spec = try #require(validation.spec)
        let tools = OpenAPIValue.array(try LibreChatAgentActions.functions(from: spec).tools).jsonText
        let expected = #"[{"type":"function","function":{"name":"a","description":"","parameters":{"type":"object","properties":{"x":{"type":"string","default":1000000000000000100},"#
            + "\"caf\u{E9}\":{\"type\":\"string\"},\"cafe\u{301}\":{\"type\":\"number\"}},\"required\":[]}}}]"
        #expect(Array(tools.utf8) == Array(expected.utf8))
    }

    @Test func invalidSpecsReportTheWebsMessages() {
        let cases: [(String, Bool, String)] = [
            (#"{"openapi":"3.0.0","paths":{"/a":{}}}"#, false, "Could not find a valid URL in `servers`"),
            (#"{"servers":[{"url":"https://x.dev"}],"paths":{}}"#, false, "No paths found in the OpenAPI spec."),
            ("servers: [", false, "Error parsing OpenAPI spec."),
            ("", false, "Error parsing OpenAPI spec."),
            (#"{"servers":[{"url":"https://x.dev"}],"paths":{"/b":{"post":{"operationId":"b"}}},"x":1}"#, true, "OpenAPI spec is valid."),
        ]
        for (input, status, message) in cases {
            let validation = LibreChatAgentActions.validate(input)
            #expect(validation.status == status, "\(input)")
            #expect(validation.message == message, "\(input)")
        }
    }

    @Test func savingSendsCredentialsOnlyOnceConfirmedAsTheWebDoes() throws {
        let stored = AgentAction(
            id: "act1",
            agentID: "agent_1",
            metadata: [
                "domain": .string("https://old.dev"),
                "api_key": .string("old"),
                "auth": .object(["type": .string("service_http")]),
                "privacy_policy_url": .string("https://old.dev/privacy"),
            ],
            endpointCount: 1
        )
        let operations = [LibreChatAgentActions.ActionOperation(name: "b", method: "post", path: "/b", domain: "HTTPS://API.Example.com:8443/v1")]

        let untouched = try LibreChatAgentActions.saveMetadata(existing: stored, rawSpec: "spec", operations: operations, auth: AgentActionAuthForm(action: stored))
        #expect(untouched == [
            "domain": .string("https://api.example.com"),
            "raw_spec": .string("spec"),
            "privacy_policy_url": .string("https://old.dev/privacy"),
        ])

        var auth = AgentActionAuthForm()
        auth.type = .serviceHTTP
        auth.apiKey = "new"
        auth.authorizationType = .custom
        auth.customAuthHeader = "X-Key"
        auth.savedAuthFields = true
        let confirmed = try LibreChatAgentActions.saveMetadata(existing: nil, rawSpec: "spec", operations: operations, auth: auth)
        #expect(confirmed["api_key"] == .string("new"))
        #expect(confirmed["auth"] == .object([
            "type": .string("service_http"),
            "authorization_type": .string("custom"),
            "custom_auth_header": .string("X-Key"),
        ]))
    }

    @Test func anActionSaveKeepsUnsavedToolChoicesAndTakesTheServersActions() {
        let edited = AgentToolSelection(tools: ["web_search", "get_a_action_old---dev", "search_action_x_mcp_srv"])
        let rebased = edited.rebasingActions(onto: ["calculator", "get_a_action_new---dev"])
        #expect(rebased.tools == ["web_search", "search_action_x_mcp_srv", "get_a_action_new---dev"])
    }
}

