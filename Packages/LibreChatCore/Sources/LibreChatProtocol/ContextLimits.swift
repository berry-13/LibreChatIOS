import Foundation
import LibreChatDomain

/// What the context limit was resolved from, so a change refetches it.
public struct ContextLimitSelection: Equatable, Hashable, Sendable {
    /// The model catalog key the token config is read under.
    public var endpoint: String
    public var model: String
    /// The explicit limit: conversation, then agent, then model spec.
    public var maxContextTokens: Double?

    public init(endpoint: String, model: String, maxContextTokens: Double? = nil) {
        self.endpoint = endpoint
        self.model = model
        self.maxContextTokens = maxContextTokens
    }
}

/// The web's `useTokenLimits`: the explicit conversation, agent and spec
/// limits, then the server-resolved token config of the model.
public enum LibreChatContextLimits {
    /// Nil when the deployment hid the meter (`contextUsage: false`).
    public static func settings(from startup: StartupConfigDTO) -> ContextUsageSettings? {
        let interface = startup.interface?.objectValue
        if interface?["contextUsage"] == .bool(false) { return nil }
        let currency = interface?["currency"]?.objectValue
        return ContextUsageSettings(
            showsCost: interface?["contextCost"] == .bool(true),
            currencyCode: currency?["code"]?.stringValue,
            currencyRate: LibreChatTokenUsage.number(currency?["rate"])
        )
    }

    /// `GET /api/endpoints/token-config?endpoint=`: model to context and rates.
    public static func tokenConfig(endpoint: String) -> APIRequest<JSONValue> {
        APIRequest(
            path: "api/endpoints/token-config",
            pathComponents: ["api", "endpoints", "token-config"],
            queryItems: [URLQueryItem(name: "endpoint", value: endpoint)]
        )
    }

    /// The model's `context` from a token-config response.
    public static func context(in config: JSONValue, selection: ContextLimitSelection) -> Double? {
        positiveNumber(config.objectValue?[selection.endpoint]?.objectValue?[selection.model]?.objectValue?["context"])
    }

    /// Resolves the provider, model and explicit limit the way the web does:
    /// an agent's own provider and model win, else a model spec preset's.
    /// `agent` is the expanded agent, required for an agents conversation.
    public static func selection(
        target: ConversationTarget?,
        conversationModel: String?,
        conversationMaxContextTokens: Double?,
        agent: JSONValue?,
        startup: StartupConfigDTO?,
        endpointsConfig: JSONValue?
    ) -> ContextLimitSelection {
        let preset = target?.spec.flatMap { spec in
            startup?.modelSpecs?.objectValue?["list"]?.arrayValue?
                .first { $0.objectValue?["name"]?.stringValue == spec }?
                .objectValue?["preset"]?.objectValue
        }
        let agentObject = agent?.objectValue
        var provider = target?.endpoint ?? ""
        var model = target?.model ?? conversationModel ?? ""
        if let agentObject {
            provider = agentObject["provider"]?.stringValue ?? provider
            model = agentObject["model"]?.stringValue ?? model
        } else if let preset {
            provider = preset["endpoint"]?.stringValue ?? provider
            if model.isEmpty { model = preset["model"]?.stringValue ?? "" }
        }
        let parameters = agentObject?["model_parameters"]?.objectValue
        return ContextLimitSelection(
            endpoint: provider == "vertexai" ? provider : catalogKey(provider: provider, endpointsConfig: endpointsConfig),
            model: model,
            maxContextTokens: conversationMaxContextTokens
                ?? positiveNumber(parameters?["maxContextTokens"])
                ?? positiveNumber(preset?["maxContextTokens"])
        )
    }

    /// `resolveModelCatalogKey`: the provider's own catalog, else its native
    /// alias, else the name the runtime serves it under.
    static func catalogKey(provider: String, endpointsConfig: JSONValue?) -> String {
        if let value = endpointsConfig?.objectValue?[provider], value != .null { return provider }
        if provider == "vertexai" { return "google" }
        return provider.lowercased() == "ollama" ? "ollama" : provider
    }

    /// The web's `toNumber`: a finite, positive number or numeric string.
    public static func positiveNumber(_ value: JSONValue?) -> Double? {
        var number: Double?
        switch value {
        case let .number(value)?: number = value
        case let .string(text)?: number = parseFloat(text)
        default: number = nil
        }
        guard let number, number.isFinite, number > 0 else { return nil }
        return number
    }

    /// `parseFloat`: the longest leading decimal literal, after whitespace.
    private static func parseFloat(_ text: String) -> Double? {
        let characters = Array(text.drop { $0.isWhitespace })
        var end = 0
        func digits() -> Int {
            let start = end
            while end < characters.count, characters[end].isASCII, characters[end].isNumber { end += 1 }
            return end - start
        }
        if end < characters.count, characters[end] == "+" || characters[end] == "-" { end += 1 }
        var mantissa = digits()
        if end < characters.count, characters[end] == "." {
            end += 1
            mantissa += digits()
        }
        guard mantissa > 0 else { return nil }
        let beforeExponent = end
        if end < characters.count, characters[end] == "e" || characters[end] == "E" {
            end += 1
            if end < characters.count, characters[end] == "+" || characters[end] == "-" { end += 1 }
            if digits() == 0 { end = beforeExponent }
        }
        return Double(String(characters[..<end]))
    }
}
