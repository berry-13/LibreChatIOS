import Foundation
import LibreChatDomain
import Testing
@testable import LibreChatProtocol

/// The web's `useTokenLimits` resolution order and the meter's config gate.
struct ContextLimitsContractTests {
    private let startup = try! JSONDecoder().decode(StartupConfigDTO.self, from: Data(#"""
    {"interface": {"contextCost": true, "currency": {"code": "eur", "rate": 0.9}},
     "modelSpecs": {"list": [{"name": "fast", "preset": {"endpoint": "Ollama", "model": "llama", "maxContextTokens": "8000"}}]}}
    """#.utf8))

    @Test func limitsResolveLikeTheWeb() throws {
        // A saved agent's provider and model win, and its own limit beats the spec's.
        let agent: JSONValue = .object(["provider": .string("vertexai"), "model": .string("gemini"), "model_parameters": .object(["maxContextTokens": .number(64000)])])
        let agentSelection = LibreChatContextLimits.selection(
            target: ConversationTarget(endpoint: "agents", agentID: "a1", spec: "fast"),
            conversationModel: nil, conversationMaxContextTokens: nil,
            agent: agent, startup: startup, endpointsConfig: .object([:])
        )
        #expect(agentSelection == ContextLimitSelection(endpoint: "vertexai", model: "gemini", maxContextTokens: 64000))

        // A spec preset supplies the provider (catalog key normalized) and a string limit.
        let spec = LibreChatContextLimits.selection(
            target: ConversationTarget(endpoint: "openAI", spec: "fast"),
            conversationModel: nil, conversationMaxContextTokens: nil,
            agent: nil, startup: startup, endpointsConfig: .object(["openAI": .object([:])])
        )
        #expect(spec == ContextLimitSelection(endpoint: "ollama", model: "llama", maxContextTokens: 8000))

        // Without an explicit limit the token config's context is used.
        let plain = LibreChatContextLimits.selection(
            target: ConversationTarget(endpoint: "openAI", model: "gpt"),
            conversationModel: nil, conversationMaxContextTokens: nil,
            agent: nil, startup: startup, endpointsConfig: .object(["openAI": .object([:])])
        )
        let config: JSONValue = .object(["openAI": .object(["gpt": .object(["context": .number(128000), "prompt": .number(2)])])])
        #expect(plain.maxContextTokens == nil)
        #expect(LibreChatContextLimits.context(in: config, selection: plain) == 128000)

        let settings = try #require(LibreChatContextLimits.settings(from: startup))
        #expect(settings == ContextUsageSettings(showsCost: true, currencyCode: "eur", currencyRate: 0.9))
        let hidden = try JSONDecoder().decode(StartupConfigDTO.self, from: Data(#"{"interface": {"contextUsage": false}}"#.utf8))
        #expect(LibreChatContextLimits.settings(from: hidden) == nil)
    }
}
