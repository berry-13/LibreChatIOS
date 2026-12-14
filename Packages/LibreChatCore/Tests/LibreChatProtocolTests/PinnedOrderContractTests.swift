import Foundation
import LibreChatDomain
import Testing
@testable import LibreChatProtocol

struct PinnedOrderContractTests {
    @Test func keysMatchTheWebEncoding() {
        #expect(LibreChatPinnedOrderAPI.key(for: .agent(id: "agent_1")) == "agent:agent_1")
        #expect(LibreChatPinnedOrderAPI.key(for: .spec(name: "fast")) == "spec:fast")
        // Length prefixed, so `a::b` + `c` and `a` + `b::c` stay distinct.
        #expect(LibreChatPinnedOrderAPI.key(for: .model(endpoint: "a::b", model: "c")) == "model:4:a::b:c")
        #expect(LibreChatPinnedOrderAPI.key(for: .model(endpoint: "a", model: "b::c")) == "model:1:a:b::c")
        #expect(LibreChatPinnedOrderAPI.key(for: ConversationID(rawValue: "c1")) == "convo:c1")
    }

    @Test func storedKeysOrderWhatTheyNameAndTheRestFollowInNaturalOrder() throws {
        let order = ["convo:c", "convo:gone", "convo:a"]
        let ordered = LibreChatPinnedOrderAPI.ordered(["a", "b", "c", "d"], by: order) { "convo:\($0)" }
        #expect(ordered == ["c", "a", "b", "d"])

        // Reordering the shown chats keeps a hidden chat's stored slot.
        let merged = LibreChatPinnedOrderAPI.merging(
            ["convo:b", "convo:a"],
            into: ["spec:fast", "convo:a", "convo:hidden", "convo:b"],
            displayed: ["spec:fast", "convo:a", "convo:b"]
        )
        #expect(merged == ["spec:fast", "convo:b", "convo:hidden", "convo:a"])

        let update = try LibreChatPinnedOrderAPI.update(["spec:fast", "convo:c"])
        #expect(update.path == "api/user/settings/pinned-order")
        let body = try #require(update.body)
        #expect(try JSONSerialization.jsonObject(with: body) as? [String: [String]] == ["pinnedOrder": ["spec:fast", "convo:c"]])
    }
}
