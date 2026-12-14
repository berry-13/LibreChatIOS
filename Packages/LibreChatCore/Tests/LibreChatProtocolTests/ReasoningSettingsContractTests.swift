import Foundation
import LibreChatDomain
import Testing
@testable import LibreChatProtocol

struct ReasoningSettingsContractTests {
    private func resolve(
        _ endpoint: String,
        _ model: String,
        isAgent: Bool = false,
        config: JSONValue? = nil,
        modelReasoning: ModelReasoning = .unknown,
        blocked: Set<String>? = nil
    ) -> ReasoningSetting? {
        ReasoningSettingResolver.resolve(
            endpoint: endpoint,
            model: model,
            isAgent: isAgent,
            config: EndpointReasoningConfig(json: config),
            modelReasoning: modelReasoning,
            blockedKeys: blocked
        )
    }

    @Test func eachProviderOffersTheControlTheWebOffers() throws {
        let openAI = try #require(resolve("openAI", "gpt-5.1"))
        #expect(openAI.key == .reasoningEffort)
        #expect(openAI.options == ["", "none", "minimal", "low", "medium", "high", "xhigh", "max"])
        #expect(resolve("openAI", "gpt-4o") == nil)

        #expect(resolve("anthropic", "claude-opus-4-6")?.key == .effort)
        let budget = try #require(resolve("anthropic", "claude-3-7-sonnet-20250219"))
        #expect(budget.key == .thinkingBudget)
        #expect(budget.range == ReasoningBudgetRange(min: 1024, max: 200_000, step: 100))

        let gemini = try #require(resolve("google", "gemini-2.5-flash-lite"))
        #expect(gemini.range?.positiveMin == 512)
        #expect(gemini.range?.max == 24576)
        #expect(resolve("google", "gemini-3-pro")?.key == .thinkingLevel)

        let bedrock = try #require(resolve("bedrock", "zai.glm-4.7"))
        #expect(bedrock.label(for: "") == "Off")
    }

    @Test func specLocksAndProviderCatalogsNarrowTheControl() throws {
        #expect(resolve("openAI", "gpt-5.1", blocked: ["reasoning_effort"]) == nil)

        // An OpenRouter-backed agent offers only the efforts the provider
        // reports, without `none` when reasoning is mandatory.
        let openRouter: JSONValue = .object([
            "type": .string("custom"),
            "customParams": .object([
                "defaultParamsEndpoint": .string("openrouter"),
                "reasoningFormat": .string("reasoning_effort")
            ])
        ])
        let narrowed = try #require(resolve(
            "custom", "vendor/model", isAgent: true, config: openRouter,
            modelReasoning: .efforts(["none", "low", "high"], mandatory: true)
        ))
        #expect(narrowed.options == ["", "low", "high"])
        #expect(resolve(
            "custom", "vendor/model", isAgent: true, config: openRouter, modelReasoning: .unsupported
        ) == nil)

        // An admin definition replaces the built-in levels.
        let custom: JSONValue = .object(["customParams": .object(["paramDefinitions": .array([
            .object(["key": .string("reasoning_effort"), "options": .array([.string("low"), .string("bogus")])])
        ])])])
        #expect(resolve("openAI", "gpt-4o", config: custom)?.options == ["low"])
    }

    @Test func overrideTravelsAsTheWebSendsAndStoresIt() throws {
        let stored = try #require(ReasoningOverride(json: .object([
            "key": .string("thinkingBudget"), "value": .number(4096)
        ])))
        #expect(stored.value == .budget(4096))
        #expect(ReasoningOverride(json: .object(["key": .string("effort"), "value": .string("minimal")])) == nil)

        let encoded = try JSONSerialization.jsonObject(with: JSONEncoder().encode(stored)) as? [String: Any]
        #expect(encoded?["key"] as? String == "thinkingBudget")
        #expect(encoded?["value"] as? Int == 4096)

        let setting = try #require(resolve("anthropic", "claude-3-7-sonnet"))
        #expect(setting.supports(stored))
        #expect(!setting.supports(try #require(ReasoningOverride(key: .thinkingBudget, value: .budget(500)))))
    }
}
