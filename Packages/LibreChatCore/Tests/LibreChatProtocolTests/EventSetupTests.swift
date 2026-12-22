import Foundation
import Testing
@testable import LibreChatProtocol

struct EventSetupTests {
    @Test func grantsAndLimitsAreIndependent() throws {
        let decoder = JSONDecoder()
        let shared = try decoder.decode(EventSetup.Access.self, from: Data(#"{"read":false,"manage":false,"use":true}"#.utf8))
        #expect(shared.canList)
        #expect(!shared.manage)
        let legacy = try decoder.decode(EventSetup.Access.self, from: Data(#"{"read":false,"manage":false}"#.utf8))
        #expect(!legacy.canList)
        let json = #"{"sources":[{"name":"Build","id":"s","url":"https://example.org/in","status":"active","rotating":true}],"configured":true,"limit":1}"#
        let list = try decoder.decode(EventSetup.Sources.self, from: Data(json.utf8))
        #expect(!list.room)
        #expect(list.sources.first?.rotating == true)
    }

    @Test func providerSuspensionAndDeleteGrants() throws {
        let json = """
        {"connections":[
          {"id":"a","provider":"github","status":"suspended","operatorSuspended":false,
           "account":{"name":"A"},"kind":"github_token","access":{"permissions":5}},
          {"id":"b","provider":"linear","status":"suspended","account":{"name":"B"},"access":{"permissions":5}}
        ]}
        """
        let items = try JSONDecoder().decode(EventSetup.Connections.self, from: Data(json.utf8)).connections
        #expect(items.map(\.held) == [false, true])
        #expect(items.map(\.canDisconnect) == [true, false])
    }

    @Test func changesAreSingleShotAndScoped() throws {
        let request = try EventSetup.mark("one", suspended: true)
        #expect(request.method == .patch)
        #expect(request.retryPolicy == .never)
        let body = try #require(request.body)
        #expect(try JSONDecoder().decode([String: String].self, from: body) == ["status": "suspended"])
        #expect(try EventSetup.remove(.tokens, id: "one").path == "api/agents/events/setup/tokens/one")
        #expect(try EventSetup.rotate("one").retryPolicy == .never)
        #expect(try EventSetup.retire("one").path.hasSuffix("/sources/one/retire"))
        #expect(throws: LibreChatProtocolError.self) { try EventSetup.create(String(repeating: "🌊", count: 33)) }
        #expect(throws: LibreChatProtocolError.self) { try EventSetup.remove(.sources, id: "..") }
        #expect(throws: LibreChatProtocolError.self) { try EventSetup.connect(" ") }
    }
}
