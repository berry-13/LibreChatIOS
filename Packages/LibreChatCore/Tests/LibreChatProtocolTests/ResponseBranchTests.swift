import Foundation
import LibreChatDomain
import LibreChatProtocol
import Testing

@Test func branchUsesServerAttributionAfterFilteringAndCacheRoundTrip() throws {
    let data = Data("""
    {"messageId":"answer","conversationId":"thread","parentMessageId":"prompt","content":[
        {"type":"text","agentId":"missing","groupId":1},
        {"type":"","agentId":"waiting","groupId":1},
        {"type":"think","think":"plan","agentId":"second","groupId":1},
        {"type":"text","text":"one","agentId":"first","groupId":1},
        {"type":"text","text":"two","agentId":"second","groupId":1}
    ]}
    """.utf8)
    let original = try JSONDecoder().decode(LibreChatMessageDTO.self, from: data).domainModel()
    let message = try JSONDecoder().decode(ChatMessage.self, from: JSONEncoder().encode(original))
    #expect(message.responseSections == [[0, 2], [1]])
    let agent = try #require(message.responseAgents[0])
    let request = try LibreChatMessagesAPI.branch(messageID: message.id, agentID: agent)
    #expect(request.method == .post)
    #expect(request.path == "api/messages/branch")
    #expect(request.retryPolicy == .never)
    let body = try #require(request.body)
    let fields = try JSONDecoder().decode([String: String].self, from: body)
    #expect(fields == ["agentId": "second", "messageId": "answer"])
}
