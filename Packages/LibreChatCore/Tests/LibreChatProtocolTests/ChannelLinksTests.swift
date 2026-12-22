import Foundation
import Testing
@testable import LibreChatProtocol

struct ChannelLinksTests {
    @Test func linksAreBoundToProviderAndDeployment() throws {
        let server = try #require(URL(string: "https://example.org/chat"))
        let fragment = String(repeating: "x", count: 43)
        let path = "https://example.org/chat/channels/link#"
        #expect(ChatProvider.slack.ticket(path + fragment, server: server) != nil)
        #expect(ChatProvider.discord.ticket(path + fragment, server: server) == nil)
        #expect(ChatProvider.discord.ticket(path + "discord." + fragment, server: server) != nil)
        for link in ["https://example.net/chat/channels/link#", "https://example.org/channels/link#",
                     "https://example.org/chat/channels/link?next=x#", "https://me@example.org/chat/channels/link#"] {
            #expect(ChatProvider.slack.ticket(link + fragment, server: server) == nil)
        }
    }

    @Test func consentRequiresCurrentPendingRevisionAndNativeProof() throws {
        func preview(_ mode: String) throws -> ChannelConsent.Preview {
            let json = """
            {"provider":"discord","authMode":"\(mode)","state":"pending","revision":"r","expiresAtMs":1000}
            """
            return try JSONDecoder().decode(ChannelConsent.Preview.self, from: Data(json.utf8))
        }
        let start = Date(timeIntervalSince1970: 0)
        let value = try preview("modal_pin")
        #expect(value.canAccept(.discord, now: start))
        #expect(!value.canAccept(.slack, now: start))
        #expect(!value.canAccept(.discord, now: start.addingTimeInterval(1)))
        #expect(try !preview("oauth").canAccept(.discord, now: start))
    }

    @Test func revocationHasNoAutomaticRetry() throws {
        let request: APIRequest<JSONValue> = try ChannelAPI.request(["channels", "links", "discord", "id"],
            method: .delete, fields: ["revision": .string("revision")])
        #expect(request.path == "api/channels/links/discord/id")
        #expect(request.retryPolicy == .never)
        #expect(request.method == .delete)
        #expect(throws: LibreChatProtocolError.self) {
            let _: APIRequest<JSONValue> = try ChannelAPI.request(["channels", ".."])
        }
    }

    @Test func providerIDsPreserveNumericBoundaries() {
        #expect(ChannelRules.snowflake("18446744073709551615"))
        #expect(!ChannelRules.snowflake("18446744073709551616"))
        #expect(!ChannelRules.snowflake("0123"))
        #expect(ChannelRules.validApp(.slack, id: "A1234", client: "123.456"))
        #expect(!ChannelRules.validApp(.slack, id: "A1234", client: "123-456"))
    }
}
