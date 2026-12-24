import Foundation
import LibreChatDomain

public struct ChatParameter: Equatable, Identifiable, Sendable {
    public enum Control: Equatable, Sendable {
        case text, toggle, stops
        case choice([String])
        case number(min: Double, max: Double, integer: Bool, positiveMin: Int? = nil)
    }

    public let id: String
    public let title: String
    public var control: Control

    init(_ key: String, _ title: String, _ control: Control) {
        id = key
        self.title = title
        self.control = control
    }

    public func accepts(_ value: ChatParameterValue) -> Bool {
        switch (control, value) {
        case (.text, .text(let text)):
            return text.utf16.count <= (id == "modelLabel" ? 200 : 32_000)
        case (.toggle, .flag): return true
        case (.stops, .stops(let stops)):
            return stops.count <= 4 && stops.allSatisfy { !$0.isEmpty && $0.utf16.count <= 32_000 }
        case (.choice(let options), .text(let value)): return options.contains(value)
        case let (.number(min, max, integer, floor), .number(n)):
            return n.isFinite && n >= min && n <= max && (!integer || n.rounded() == n)
                && (n == min || floor.map { n >= Double($0) } ?? true)
        default: return false
        }
    }
}

/// Matches the web parameter panel. Only keys from a known provider schema
/// can enter a request. Custom definitions refine controls within that schema.
public struct ChatParameterPolicy: Equatable, Sendable {
    public let fields: [ChatParameter]
    private let routing: JSONValue?

    public static let openAIKeys: Set<String> = ["openAI", "azureOpenAI", "custom", "openrouter"]

    public static func exclusions(
        startup: StartupConfigDTO, endpoint: String, provider: String, model: String, spec: String?
    ) -> Set<String> {
        let map = startup.endpointsDropParamsMap
        let normalized = endpoint.lowercased() == "ollama" ? "ollama" : endpoint
        let entry = map?[endpoint] ?? map?[normalized]
        let drops = entry?.arrayValue ?? entry?[model]?.arrayValue ?? []
        let aliases = ["maxTokens": "max_tokens", "topP": "top_p",
                       "frequencyPenalty": "frequency_penalty", "presencePenalty": "presence_penalty"]
        var blocked = Set(drops.compactMap(\.stringValue).map {
            openAIKeys.contains(provider) ? aliases[$0] ?? $0 : $0
        })
        if startup.modelSpecs?["enforce"]?.boolValue == true, let spec, !spec.isEmpty {
            let item = startup.modelSpecs?["list"]?.arrayValue?.first { $0["name"]?.stringValue == spec }
            guard let preset = item?["preset"]?.objectValue else { return allKeys }
            blocked.formUnion(preset.keys)
        }
        return blocked
    }

    public init(
        target: ConversationTarget, startup: StartupConfigDTO, endpoint: JSONValue?,
        reasoning: ModelReasoning = .unknown, webSearchAllowed: Bool = true
    ) {
        let config = EndpointReasoningConfig(json: endpoint)
        let type = config.type ?? target.endpointType ?? target.endpoint
        let provider = config.defaultParamsEndpoint ?? type
        let model = target.model ?? ""
        guard startup.interface?["parameters"]?.boolValue == true,
              !model.isEmpty, target.agentID == nil, target.assistantID == nil,
              !["agents", "assistants", "azureAssistants"].contains(type) else {
            fields = []
            routing = nil
            return
        }
        let family = type == "bedrock"
            ? "bedrock-" + ReasoningSettingResolver.modelKey(endpoint: type, model: model)
            : provider
        var omitted = Self.exclusions(
            startup: startup, endpoint: target.endpoint, provider: provider, model: model, spec: target.spec
        )
        if !webSearchAllowed { omitted.insert("web_search") }
        if config.reasoningFormat == "disabled" {
            omitted.formUnion(["reasoning_effort", "reasoning_summary", "reasoning_mode", "reasoning_context"])
        }
        let overrides = endpoint?["customParams"]?["paramDefinitions"]?.arrayValue ?? []
        let regions = endpoint?["availableRegions"]?.arrayValue?.compactMap(\.stringValue) ?? []
        let schema = Self.schema(family, model: model, config: config, reasoning: reasoning, regions: regions)
        fields = schema.compactMap { field in
            guard !omitted.contains(field.id) else { return nil }
            guard let override = overrides.last(where: { $0["key"]?.stringValue == field.id }) else { return field }
            var result = field
            switch field.control {
            case let .number(min, max, integer, positiveMin):
                let low = override["range"]?["min"]?.doubleValue ?? min
                let high = override["range"]?["max"]?.doubleValue ?? max
                guard low.isFinite, high.isFinite, low <= high else { return nil }
                let floor = override["range"]?["positiveMin"]?.intValue ?? positiveMin
                result.control = .number(min: low, max: high, integer: integer, positiveMin: floor)
            case .choice:
                if let options = override["options"]?.arrayValue?.compactMap(\.stringValue) {
                    guard !options.isEmpty else { return nil }
                    result.control = .choice(options)
                }
            default: break
            }
            return result
        }
        if provider == "openAI" || provider == "azureOpenAI" {
            let routes = endpoint?["responsesApiRouting"]
            let base = model.replacingOccurrences(of: #"^(gpt-\d+)\.\d+(?=-)"#, with: "$1", options: .regularExpression)
            let release = ReasoningSettingResolver.firstMatch(model, #"^gpt-6(?:\.\d+)?-(astra|sol|terra|luna)"#)
            var route = routes?[model]
            if route == nil, provider == "openAI" { route = routes?[base] }
            if route == nil, let release, let tier = release.split(separator: "-").last {
                route = routes?["gpt-6-\(tier)-*"] ?? routes?["\(release)-*"]
            }
            routing = route ?? routes?["*"]
        } else {
            routing = nil
        }
    }

    /// Both generation and preset review use the target instructions unless
    /// the editor actually controls that field. A reset on such an editor
    /// deliberately clears it. Bedrock's system field is independent.
    public func effectiveInstructions(target: ConversationTarget?, edits: ChatParameters?) -> String? {
        guard let edits, let field = fields.first(where: { $0.id == "promptPrefix" }) else {
            return target?.promptPrefix
        }
        guard let value = edits[field.id], field.accepts(value), case .text(let text) = value else { return nil }
        return text
    }

    public func filtered(_ values: ChatParameters) -> ChatParameters {
        var result: ChatParameters = [:]
        for field in fields {
            if let value = values[field.id], field.accepts(value) { result[field.id] = value }
        }
        if case let .flag(on) = result["useResponsesApi"] {
            let route = result["web_search"] == .flag(true) ? routing?["withWebSearch"] ?? routing : routing
            if let effective = route?[on ? "on" : "off"]?.boolValue {
                result["useResponsesApi"] = .flag(effective)
            }
        }
        return result
    }

    private static let providers = [
        "openAI", "azureOpenAI", "custom", "openrouter", "anthropic", "google",
        "bedrock-anthropic", "bedrock-cohere", "bedrock-mistral", "bedrock-meta",
        "bedrock-ai21", "bedrock-amazon", "bedrock-deepseek", "bedrock-openai",
        "bedrock-moonshot", "bedrock-moonshotai", "bedrock-zai"
    ]

    public static let titles: [String: String] = {
        var result: [String: String] = [:]
        for provider in providers {
            let fields = schema(
                provider, model: "claude-3-5-sonnet", config: .init(json: nil),
                reasoning: .unknown, regions: ["region"]
            )
            for field in fields { result[field.id] = field.title }
        }
        return result
    }()

    public static let allKeys = Set(titles.keys)

    private static func schema(
        _ family: String, model: String, config: EndpointReasoningConfig,
        reasoning: ModelReasoning, regions: [String]
    ) -> [ChatParameter] {
        guard providers.contains(family) else { return [] }
        let openAI = openAIKeys.contains(family)
        let bedrock = family.hasPrefix("bedrock-")
        let google = family == "google"
        let claude = family == "anthropic" || family == "bedrock-anthropic"
        let moonshot = ["bedrock-moonshot", "bedrock-moonshotai"].contains(family)
        let system = moonshot || family == "bedrock-anthropic"
        let cohere = family == "bedrock-cohere"
        let xhigh = ReasoningSettingResolver.supportsGeminiXHighThinking(model)
        let carbon = ReasoningSettingResolver.isGeminiCarbon(model)
        let helium = ReasoningSettingResolver.isGeminiHelium(model)
        let fixed = ClaudeFamily.hasAlwaysOnThinking(model) || ClaudeFamily.hasBetweenToolsThinkingFloor(model)
            || ClaudeFamily.hasAdaptiveHaikuThinking(model) || (google && (xhigh || carbon))
        let release = ReasoningSettingResolver.firstMatch(model, #"^gpt-6(?:\.\d+)?-(astra|sol|terra|luna)(?=-|$)"#) ?? ""
        let mandatory = ReasoningSettingResolver.alwaysReasons(release)
            && (config.firstPartyRouting[model] ?? config.firstPartyRouting["\(release)-*"] ?? false)
        let cyber = family == "openAI" && ReasoningSettingResolver.isGPT6Cyber(model)
        let googleMax: Double = ReasoningSettingResolver.isGeminiLongDecode(model) ? 524_288 : (xhigh ? 65536 : 65535)
        let outputMax: Double = google ? googleMax : (mandatory || cyber || family == "anthropic" ? 128000 : 2_147_483_647)
        var fields: [ChatParameter] = [
            .init("modelLabel", "Model label", .text),
            .init(system ? "system" : "promptPrefix", "System instructions", .text),
            .init("maxContextTokens", "Context tokens", .number(min: google ? 10 : 1, max: google ? 2000000 : 2147483647, integer: true)),
            .init(openAI ? "max_tokens" : (bedrock ? "maxTokens" : "maxOutputTokens"), "Output tokens",
                  .number(min: 1, max: outputMax, integer: true))
        ]
        if !fixed && !mandatory {
            fields.append(.init("temperature", "Temperature", .number(min: 0, max: openAI || google ? 2 : 1, integer: false)))
            fields.append(.init(openAI ? "top_p" : "topP", "Top P",
                                .number(min: cohere ? 0.01 : 0, max: cohere ? 0.99 : 1, integer: false)))
            if claude || google {
                fields.append(.init("topK", "Top K", .number(min: bedrock ? 0 : 1, max: bedrock ? 500 : 40, integer: true)))
            }
        }
        if openAI {
            fields += [
                .init("frequency_penalty", "Frequency penalty", .number(min: -2, max: 2, integer: false)),
                .init("presence_penalty", "Presence penalty", .number(min: -2, max: 2, integer: false)),
                .init("imageDetail", "Image detail", .choice(["low", "auto", "high"])),
                .init("verbosity", "Verbosity", .choice(["", "low", "medium", "high"])),
                .init("useResponsesApi", "Use Responses API", .toggle),
                .init("disableStreaming", "Disable streaming", .toggle)
            ]
            if !cyber {
                let modes = mandatory && release == "gpt-6.3-astra" ? ["", "standard"] : ["", "standard", "pro"]
                fields += [
                    .init("reasoning_summary", "Reasoning summary", .choice(["", "auto", "concise", "detailed"])),
                    .init("reasoning_mode", "Reasoning mode", .choice(modes)),
                    .init("reasoning_context", "Reasoning context", .choice(["", "auto", "current_turn", "all_turns"]))
                ]
            }
        }
        if openAI || system { fields.append(.init("stop", "Stop sequences", .stops)) }
        if (openAI && !cyber) || moonshot || family == "bedrock-zai" {
            var levels = openAI ? ["", "none", "minimal", "low", "medium", "high", "xhigh", "max"] : ["", "low", "medium", "high"]
            if ReasoningSettingResolver.matches(model, #"(^|/)grok-4[.-]7($|[-:])"#) {
                levels = ["", "low", "medium", "high", "xhigh"]
            } else if mandatory || (!release.isEmpty && !release.hasSuffix("astra")) {
                levels.removeAll { $0 == "minimal" || (mandatory && $0 == "none") }
            }
            if family == "openrouter" {
                switch reasoning {
                case .unsupported: levels = []
                case .efforts(let offered, let required):
                    levels = levels.filter { $0.isEmpty || (offered.contains($0) && !(required && $0 == "none")) }
                case .unknown: break
                }
            }
            if let declared = config.modelReasoningEfforts[model] { levels = [""] + declared.filter { !$0.isEmpty } }
            if levels.count > 1 || config.hasExplicitReasoningEffort {
                fields.append(.init("reasoning_effort", "Reasoning effort", .choice(levels)))
            }
        }
        if claude || google {
            if !ClaudeFamily.hasAlwaysOnThinking(model) { fields.append(.init("thinking", "Thinking", .toggle)) }
            if !fixed {
                let bounds = ReasoningSettingResolver.googleThinkingBudgetBounds(model)
                fields.append(.init("thinkingBudget", "Thinking budget", .number(
                    min: google ? -1 : 1024, max: google ? Double(bounds?.max ?? 32000) : 200000,
                    integer: true, positiveMin: google ? bounds?.min : nil
                )))
            }
            if google {
                var levels = ["", "low", "medium", "high"]
                if !fixed || helium { levels.insert("minimal", at: 1) }
                if xhigh { levels.append("xhigh") }
                fields.append(.init("thinkingLevel", "Thinking level", .choice(levels)))
                fields.append(.init("url_context", "URL context", .toggle))
            } else {
                fields.append(.init("effort", "Effort", .choice(["", "low", "medium", "high", "xhigh", "max"])))
                fields.append(.init("thinkingDisplay", "Thinking display", .choice(["auto", "summarized", "omitted", "updates"])))
            }
        }
        let cache = !["claude-3-5-sonnet-latest", "claude-3.5-sonnet-latest"].contains(where: model.contains)
            && (ClaudeFamily.isMythosClass(model) || ReasoningSettingResolver.matches(model, #"claude-(3-|3\.[57]|(sonnet|opus|haiku)[-.]?[4-9]|[4-9]|\d{2,})"#))
        if (family == "anthropic" && cache) || family == "openrouter"
            || (bedrock && !moonshot && !cohere && !["bedrock-mistral", "bedrock-zai"].contains(family)) {
            fields.append(.init("promptCache", "Prompt caching", .toggle))
            fields.append(.init("promptCacheTtl", "Cache lifetime", .choice(["5m", "1h"])))
        }
        if bedrock && !regions.isEmpty { fields.append(.init("region", "Region", .choice(regions))) }
        if !bedrock { fields.append(.init("web_search", "Web search", .toggle)) }
        fields.append(.init("resendFiles", "Resend files", .toggle))
        fields.append(.init("fileTokenLimit", "File token limit", .number(min: 1, max: 2147483647, integer: true)))
        return fields
    }
}

extension ChatParameterValue {
    public init?(wire: JSONValue) {
        switch wire {
        case .bool(let value): self = .flag(value)
        case .string(let value): self = .text(value)
        case .number(let value): self = .number(value)
        case .array(let array):
            let stops = array.compactMap(\.stringValue)
            guard stops.count == array.count else { return nil }
            self = .stops(stops)
        default: return nil
        }
    }
}

/// Keep list projections light. Only a full conversation read can supply
/// parameter values for another turn.
public struct ConversationDetailDTO: Decodable, Sendable {
    private let conversation: LibreChatConversationDTO
    private let values: ChatParameters

    public init(from decoder: Decoder) throws {
        conversation = try LibreChatConversationDTO(from: decoder)
        let container = try decoder.container(keyedBy: ParameterKey.self)
        var settings: ChatParameters = [:]
        for key in container.allKeys where key.stringValue != "promptPrefix" {
            if let value = try? container.decode(ChatParameterValue.self, forKey: key) {
                settings[key.stringValue] = value
            }
        }
        values = settings
    }

    public func domainModel() throws -> Conversation {
        var result = try conversation.domainModel()
        if !values.isEmpty { result.savedParameters = values }
        return result
    }
}

private struct ParameterKey: CodingKey {
    let stringValue: String
    var intValue: Int? { nil }
    init?(intValue: Int) { nil }
    init?(stringValue: String) {
        guard ChatParameterPolicy.allKeys.contains(stringValue) else { return nil }
        self.stringValue = stringValue
    }
}

/// LibreChat expects settings beside the routing fields. A parameter must
/// never be able to replace a message, key, conversation or endpoint.
public struct ParameterizedBody<Base: Encodable & Sendable>: Encodable, Sendable {
    private let base: Base
    private let parameters: ChatParameters

    public init(_ base: Base, parameters: ChatParameters) {
        self.base = base
        self.parameters = parameters
    }

    public func encode(to encoder: Encoder) throws {
        try base.encode(to: encoder)
        var container = encoder.container(keyedBy: ParameterKey.self)
        for (name, value) in parameters {
            guard let key = ParameterKey(stringValue: name), name != "promptPrefix" else {
                throw LibreChatProtocolError.encoding("Unsupported parameter.")
            }
            try container.encode(value, forKey: key)
        }
    }
}
