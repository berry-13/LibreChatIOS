import Foundation
import LibreChatDomain
import Testing
@testable import LibreChatProtocol

struct MCPAppsContractTests {
    @Test func aUIResourcesAttachmentBecomesItsAppsWithTheBridgeToolResult() throws {
        let attachment = try JSONDecoder().decode(JSONValue.self, from: Data(#"""
        {"type":"ui_resources","messageId":"m1","toolCallId":"call_1","ui_resources":[
          {"resourceId":"r1","uri":"ui://weather/view","mimeType":"text/html;profile=mcp-app",
           "serverName":"weather","toolName":"forecast","serverBinding":"b1",
           "toolArgs":{"city":"Rome"},"structuredContent":{"temp":21},
           "csp":{"connectDomains":["https://api.weather.test","javascript:alert(1)"]},
           "permissions":{"camera":{},"clipboardWrite":{}}},
          {"resourceId":"r2","uri":"ui://legacy","mimeType":"text/html","text":"<p>hi</p>"}
        ]}
        """#.utf8))

        let contents = try #require(LibreChatMCPApps.contents(fromAttachment: attachment))
        #expect(contents.count == 1)
        guard case let .mcpApp(app) = contents.first else {
            Issue.record("expected an MCP App")
            return
        }
        #expect(app.toolCallID == "call_1")
        #expect(app.isApp)
        #expect(app.csp?.connectDomains == ["https://api.weather.test"])
        #expect(app.permissions == MCPAppPermissions(geolocation: false, clipboardWrite: true))
        let resultData = try #require(app.toolResultJSON?.data(using: .utf8))
        let result = try JSONDecoder().decode(JSONValue.self, from: resultData)
        #expect(result == .object([
            "content": .array([]),
            "structuredContent": .object(["temp": .number(21)]),
        ]))
    }

    @Test func linksOpenOnlyForDeclaredEgressHostsAsTheWebAllows() {
        let csp = MCPAppCSP(connectDomains: ["https://*.weather.test", "http://maps.test:8080"])
        #expect(MCPAppSecurity.isAllowedLink(URL(string: "https://api.weather.test/x")!, csp: csp))
        #expect(!MCPAppSecurity.isAllowedLink(URL(string: "https://weather.test/")!, csp: csp))
        #expect(!MCPAppSecurity.isAllowedLink(URL(string: "http://api.weather.test/")!, csp: csp))
        #expect(MCPAppSecurity.isAllowedLink(URL(string: "http://maps.test:8080/a")!, csp: csp))
        #expect(!MCPAppSecurity.isAllowedLink(URL(string: "http://maps.test/a")!, csp: csp))
        #expect(!MCPAppSecurity.isAllowedLink(URL(string: "https://evil.test")!, csp: nil))
    }

    @Test func theSandboxMustBeAnotherOriginAndCarriesTheParentAndPolicy() throws {
        let host = URL(string: "https://chat.example.com")!
        #expect(MCPAppSecurity.sandboxURL(URL(string: "https://chat.example.com/api/mcp/sandbox"), hostOrigin: host) == nil)
        let sandbox = try #require(MCPAppSecurity.sandboxURL(
            URL(string: "https://sandbox.example.com/api/mcp/sandbox"),
            hostOrigin: host
        ))
        let (url, applied) = MCPAppSecurity.sandboxURL(
            sandbox,
            csp: MCPAppCSP(connectDomains: ["https://api.test/a&b=c"])
        )
        #expect(applied?.connectDomains == ["https://api.test/a&b=c"])
        let items = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
        #expect(items.first { $0.name == "parentOrigin" }?.value == "https://chat.example.com")
        #expect(items.first { $0.name == "csp" }?.value == #"{"connectDomains":["https://api.test/a&b=c"]}"#)
    }

    @Test func theStartupPolicyKeepsItsLimitsAndSandbox() {
        let policy = LibreChatMCPApps.policy(from: .object([
            "enabled": .bool(true),
            "sandboxUrl": .string("https://sandbox.example.com/api/mcp/sandbox"),
            "maxActiveViews": .number(2),
        ]))
        #expect(policy?.enabled == true)
        #expect(policy?.maxActiveViews == 2)
        #expect(policy?.maxActionPreviewChars == MCPAppsPolicy.defaultActionPreviewChars)
        #expect(policy?.sandboxURL?.host() == "sandbox.example.com")
    }
}
