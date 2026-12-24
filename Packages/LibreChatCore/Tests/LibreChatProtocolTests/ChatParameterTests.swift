import Foundation
import LibreChatDomain
import Testing
@testable import LibreChatProtocol

struct ChatParameterTests {
    private func policy(
        _ endpoint: String, _ model: String, config: JSONValue? = nil,
        drops: JSONValue? = nil, spec: String? = nil
    ) -> ChatParameterPolicy {
        var startup = StartupConfigDTO()
        startup.interface = .object(["parameters": .bool(true)])
        startup.endpointsDropParamsMap = drops
        startup.modelSpecs = .object(["enforce": .bool(true)])
        return ChatParameterPolicy(
            target: .init(endpoint: endpoint, model: model, spec: spec), startup: startup, endpoint: config
        )
    }

    @Test func providerNamesAndModelExclusionsAreAppliedBeforeSending() {
        let values: ChatParameters = [
            "temperature": .number(1.5), "top_p": .number(0.7), "topP": .number(0.8),
            "model": .text("untrusted"), "web_search": .flag(false)
        ]
        let drops: JSONValue = .object(["openAI": .object(["gpt-5": .array([.string("topP")])])])
        let first = policy("openAI", "gpt-5", drops: drops)
        #expect(first.filtered(values) == ["temperature": .number(1.5), "web_search": .flag(false)])
        #expect(policy("openAI", "gpt-4", drops: drops).filtered(values)["top_p"] == .number(0.7))
        let bedrock = policy("bedrock", "us.anthropic.claude-3-5-sonnet")
        #expect(bedrock.filtered(values) == ["topP": .number(0.8)])
        #expect(policy("openAI", "gpt-5", spec: "hidden").fields.isEmpty)
    }

    @Test func fixedSamplingAndBudgetBoundsFollowTheModel() {
        let gemini = policy("google", "gemini-4-neon")
        let values: ChatParameters = [
            "thinkingLevel": .text("xhigh"), "thinkingBudget": .number(1000), "temperature": .number(1)
        ]
        #expect(gemini.filtered(values) == ["thinkingLevel": .text("xhigh")])
        let pro = policy("google", "gemini-2.5-pro")
        #expect(pro.filtered(["thinkingBudget": .number(127)]).isEmpty)
        #expect(pro.filtered(["thinkingBudget": .number(-1)])["thinkingBudget"] == .number(-1))
    }

    @Test func newerModelsOfferOnlyTheControlsTheyAccept() {
        let sonnet = policy("anthropic", "claude-sonnet-5-6").fields.map(\.id)
        #expect(!sonnet.contains("thinking") && !sonnet.contains("temperature") && sonnet.contains("effort"))
        #expect(policy("anthropic", "claude-sonnet-5-5").fields.map(\.id).contains("thinking"))

        let helium = policy("google", "gemini-helium")
        #expect(helium.filtered(["thinkingLevel": .text("minimal"), "temperature": .number(1)])
            == ["thinkingLevel": .text("minimal")])
        #expect(policy("google", "gemini-4-carbon").filtered(["maxOutputTokens": .number(500_000)]).count == 1)
    }

    @Test func customBudgetFloorPreservesAutomaticSelection() {
        let config: JSONValue = .object(["customParams": .object(["paramDefinitions": .array([
            .object(["key": .string("thinkingBudget"), "range": .object([
                "min": .number(-1), "max": .number(10000), "positiveMin": .number(1024)
            ])])
        ])])])
        let rules = policy("google", "gemini-2.5-pro", config: config)
        #expect(rules.filtered(["thinkingBudget": .number(128)]).isEmpty)
        #expect(rules.filtered(["thinkingBudget": .number(-1)])["thinkingBudget"] == .number(-1))
        #expect(rules.filtered(["thinkingBudget": .number(1024)])["thinkingBudget"] == .number(1024))
    }

    @Test func customRangesCannotReintroduceDroppedKeys() {
        let config: JSONValue = .object([
            "type": .string("custom"),
            "customParams": .object(["paramDefinitions": .array([
                .object(["key": .string("temperature"), "range": .object(["max": .number(0.5)])]),
                .object(["key": .string("top_p")])
            ])])
        ])
        let rules = policy("Ollama", "local", config: config, drops: .object(["ollama": .array([.string("topP")])]))
        #expect(rules.filtered(["temperature": .number(1), "top_p": .number(1)]).isEmpty)
        #expect(rules.filtered(["temperature": .number(0.5)]) == ["temperature": .number(0.5)])
    }
}

extension ChatParameterTests {
    @Test func savedSettingsRoundTripBesideGenerationFieldsWithoutCopyingRouting() throws {
        let json = Data(#"""
        {"conversationId":"c1","endpoint":"openAI","model":"gpt-5","temperature":0.4,
         "stop":["done"],"resendFiles":false,"unknown":true}
        """#.utf8)
        let detail = try JSONDecoder().decode(ConversationDetailDTO.self, from: json).domainModel()
        let settings = try #require(detail.savedParameters)
        #expect(settings == ["temperature": .number(0.4), "stop": .stops(["done"]), "resendFiles": .flag(false)])
        struct Base: Encodable { let conversationId = "c1" }
        let bytes = try JSONEncoder().encode(ParameterizedBody(Base(), parameters: settings))
        let wire = try JSONDecoder().decode(JSONValue.self, from: bytes)
        #expect(wire["conversationId"] == .string("c1"))
        #expect(wire["resendFiles"] == .bool(false))
        #expect(wire["stop"] == .array([.string("done")]))
        #expect(throws: LibreChatProtocolError.self) {
            try JSONEncoder().encode(ParameterizedBody(Base(), parameters: ["conversationId": .text("other")]))
        }
    }
}

extension ChatParameterTests {
    @Test func contextLimitFollowsEditsResetAndDiscard() {
        var chat = Conversation(id: .init(rawValue: "chat"), title: "Test", maxContextTokens: 4096)
        chat.parameterEdits = ["maxContextTokens": .number(8192)]
        #expect(chat.effectiveContextTokens == 8192)
        chat.parameterEdits = [:]
        #expect(chat.effectiveContextTokens == nil)
        chat.discardParameterEdits()
        #expect(!chat.hasPendingParameters)
        #expect(chat.effectiveContextTokens == 4096)
    }
}

extension ChatParameterTests {
    @Test func instructionResetOnlyClearsAnEditablePrefix() {
        let target = ConversationTarget(endpoint: "openAI", model: "gpt-5", promptPrefix: "Brief")
        let hidden = policy("openAI", "gpt-5", drops: .object(["openAI": .array([.string("promptPrefix")])]))
        let editable = policy("openAI", "gpt-5")
        #expect(hidden.effectiveInstructions(target: target, edits: [:]) == "Brief")
        #expect(editable.effectiveInstructions(target: target, edits: [:]) == nil)
        #expect(editable.effectiveInstructions(target: target, edits: nil) == "Brief")
    }

    @Test func presetReviewKeepsIndependentInstructionsAndRemovesExcludedSettings() {
        let target = ConversationTarget(endpoint: "bedrock", model: "anthropic.claude-3-5-sonnet", promptPrefix: "Brief")
        var chat = Conversation(id: .init(rawValue: "chat"), title: "Test", target: target)
        chat.parameterEdits = ["system": .text("Include examples"), "temperature": .number(0.5)]
        let policy = policy("bedrock", "anthropic.claude-3-5-sonnet",
                            drops: .object(["bedrock": .array([.string("temperature")])]))
        #expect(policy.presetSettings(from: chat) == [
            "system": .text("Include examples"), "promptPrefix": .text("Brief")
        ])
    }
}
