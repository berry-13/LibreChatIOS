import Foundation
import LibreChatDomain
import Testing
@testable import LibreChatProtocol

/// Expected figures are the web's `deriveTokenUsageView` output for the same
/// messages (built `@librechat/chat`), with no live run.
struct TokenUsageContractTests {
    private func view(_ json: String, tail: String, max: Int) throws -> TokenUsageView {
        let dtos = try JSONDecoder().decode([LibreChatMessageDTO].self, from: Data(json.utf8))
        let messages = try dtos.map { try $0.domainModel(defaultConversationID: ConversationID(rawValue: "c1")) }
        return TokenUsageView(TokenUsageInputs(index: TokenUsageIndex(messages: messages), tailID: tail, maxContextTokens: max))
    }

    @Test func anOverWindowBranchEstimatesLikeTheWeb() throws {
        let view = try view(#"[{"messageId": "u1", "parentMessageId": "00000000-0000-0000-0000-000000000000", "isCreatedByUser": true, "text": "hello there", "tokenCount": 40}, {"messageId": "a1", "parentMessageId": "u1", "isCreatedByUser": false, "tokenCount": 50, "content": [{"type": "text", "text": "Hi"}], "metadata": {"usage": {"input": 40, "output": 50, "cacheWrite": 0, "cacheRead": 10, "cost": 0.002}}}, {"messageId": "u2", "parentMessageId": "a1", "isCreatedByUser": true, "text": "look this up", "quotes": ["a quoted passage of text"], "tokenCount": 3}, {"messageId": "a2", "parentMessageId": "u2", "isCreatedByUser": false, "content": [{"type": "think", "think": "hmm"}, {"type": "tool_call", "tool_call": {"name": "search", "args": {"q": "café ☕", "n": 1.5}, "output": "result text here"}}, {"type": "text", "text": "Found it."}], "metadata": {"usage": {"input": 90, "output": 20, "cacheWrite": 5, "cacheRead": 0}}}, {"messageId": "a3", "parentMessageId": "u2", "isCreatedByUser": false, "tokenCount": 30, "content": [{"type": "tool_call", "tool_call": {"name": "calc", "args": null, "outputLength": 40}}], "metadata": {"usage": {"input": 95, "output": 30, "cacheWrite": 0, "cacheRead": 0, "cost": 0.001}}}]"#, tail: "a3", max: 120)
        #expect(view.isEstimate)
        #expect(view.usedTokens == 89)
        #expect(view.percent == Double(89) / 120 * 100)
        #expect(view.estimatedTokens == 9)
        #expect(view.messageTokens == 89)
        #expect(view.messagesPruned)
        #expect(view.toolCallTokens == 12)
        #expect(view.compactionReclaim == 40)
        #expect([view.branchUsage.input, view.branchUsage.output, view.branchUsage.cacheRead] == [135, 80, 10] as [Int])
        #expect(abs(view.branchUsage.cost - 0.003) < 1e-12 && view.branchUsage.costKnown)
        #expect([view.totalUsage.input, view.totalUsage.output, view.totalUsage.cacheWrite] == [225, 100, 5] as [Int])
        #expect(!view.totalUsage.costKnown)
    }

    @Test func aPersistedSnapshotDrivesTheMeterAndRunway() throws {
        let view = try view(#"[{"messageId": "u1", "parentMessageId": "00000000-0000-0000-0000-000000000000", "isCreatedByUser": true, "text": "hi", "tokenCount": 10}, {"messageId": "a1", "parentMessageId": "u1", "isCreatedByUser": false, "tokenCount": 20, "text": "yo", "metadata": {"contextUsage": {"model": "m", "provider": "p", "contextBudget": 1000, "remainingContextTokens": 900, "breakdown": {"maxContextTokens": 1000, "instructionTokens": 50, "messageTokens": 40, "summaryTokens": 0, "toolSchemaTokens": 5}}}}, {"messageId": "u2", "parentMessageId": "a1", "isCreatedByUser": true, "text": "more", "tokenCount": 15}, {"messageId": "a2", "parentMessageId": "u2", "isCreatedByUser": false, "tokenCount": 25, "text": "ok", "metadata": {"contextUsage": {"model": "m", "provider": "p", "contextBudget": 1000, "remainingContextTokens": 850, "cacheRead": 12, "completedOutputTokens": 25, "breakdown": {"maxContextTokens": 1000, "instructionTokens": 50, "messageTokens": 90, "summaryTokens": 0, "toolSchemaTokens": 5, "toolMessageTokens": 7}}}}]"#, tail: "a2", max: 120)
        #expect(!view.isEstimate)
        #expect(view.usedTokens == 175)
        #expect(view.maxTokens == 1000)
        #expect(view.percent == 17.5)
        #expect(view.toolCallTokens == 7)
        #expect(view.runwayTurns == 16)
        #expect(view.compactionReclaim == 75)
        #expect(view.cacheRead == 12)
    }

    @Test func hostileStoredLengthsDoNotTrapHistoryDecoding() throws {
        let view = try view(#"[{"messageId": "a1", "parentMessageId": "00000000-0000-0000-0000-000000000000", "isCreatedByUser": false, "content": [{"type": "tool_call", "tool_call": {"name": "x", "argsLength": 1e100, "outputLength": -1e300}}, {"type": "tool_call", "tool_call": {"name": "y", "argsLength": 1e100, "outputLength": 1e100}}]}]"#, tail: "a1", max: 120)
        #expect(view.isEstimate && view.usedTokens <= tokenCountCeiling)
    }
}
