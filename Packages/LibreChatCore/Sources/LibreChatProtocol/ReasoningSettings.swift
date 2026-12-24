import Foundation
import LibreChatDomain

extension ReasoningOverride {
    /// Reads a `reasoningOverride` as LibreChat stores it on a user message.
    public init?(json: JSONValue) {
        guard let object = json.objectValue,
              let key = object["key"]?.stringValue.flatMap(ReasoningKey.init(rawValue:)),
              let raw = object["value"] else { return nil }
        if key == .thinkingBudget {
            guard let number = raw.doubleValue, number.rounded() == number, let budget = raw.intValue else {
                return nil
            }
            self.init(key: key, value: .budget(budget))
        } else {
            guard let level = raw.stringValue else { return nil }
            self.init(key: key, value: .level(level))
        }
    }
}

/// A thinking budget's bounds. `min` can be a sentinel (Google's -1, decide
/// automatically) with `positiveMin` the real floor for chosen values.
public struct ReasoningBudgetRange: Equatable, Sendable {
    public var min: Int
    public var max: Int
    public var step: Int
    public var positiveMin: Int?

    public init(min: Int, max: Int, step: Int, positiveMin: Int? = nil) {
        self.min = min
        self.max = max
        self.step = step
        self.positiveMin = positiveMin
    }

    /// LibreChat's `clampSettingRange`.
    public func clamp(_ value: Int) -> Int {
        if let positiveMin {
            if value == min { return min }
            if value < Swift.max(min, 0) { return min }
            return Swift.min(Swift.max(value, positiveMin), max)
        }
        return Swift.min(Swift.max(value, min), max)
    }
}

/// The thinking control one model offers: a list of levels, or a budget.
public struct ReasoningSetting: Equatable, Sendable {
    public var key: ReasoningKey
    /// Levels in display order, Auto first when offered. Nil for a budget.
    public var options: [String]?
    public var range: ReasoningBudgetRange?
    public var defaultValue: JSONValue?
    var labels: [String: String]

    /// The word shown for a level, as the web's composer names it.
    public func label(for level: String) -> String {
        if let mapped = labels[level] { return mapped }
        if level.isEmpty { return "Auto" }
        return level.prefix(1).uppercased() + level.dropFirst()
    }

    /// The level or budget a turn runs at when nothing was picked.
    public var defaultOverride: ReasoningOverride? {
        switch defaultValue {
        case let .string(level)?: ReasoningOverride(key: key, value: .level(level))
        case let .number(number)? where number.rounded() == number:
            ReasoningOverride(key: key, value: .budget(Int(number)))
        default: nil
        }
    }

    /// LibreChat's `isReasoningOverrideSupported`.
    public func supports(_ override: ReasoningOverride) -> Bool {
        guard override.key == key else { return false }
        switch override.value {
        case let .budget(budget):
            return range.map { $0.clamp(budget) == budget } ?? true
        case let .level(level):
            return options?.contains(level) ?? true
        }
    }

    /// The bounds a budget is entered within when the definition names none.
    public var effectiveRange: ReasoningBudgetRange {
        range ?? ReasoningBudgetRange(min: -1, max: 200_000, step: 1)
    }
}

/// What an endpoint's `/api/endpoints` entry says about thinking controls.
public struct EndpointReasoningConfig: Equatable, Sendable {
    public var type: String?
    public var defaultParamsEndpoint: String?
    public var reasoningFormat: String?
    var paramDefinitions: [PartialDefinition]?
    var modelReasoningEfforts: [String: [String]]
    var firstPartyRouting: [String: Bool]

    public init(json: JSONValue?) {
        let object = json?.objectValue ?? [:]
        let customParams = object["customParams"]?.objectValue
        type = object["type"]?.stringValue
        defaultParamsEndpoint = customParams?["defaultParamsEndpoint"]?.stringValue
        reasoningFormat = customParams?["reasoningFormat"]?.stringValue
        paramDefinitions = customParams?["paramDefinitions"]?.arrayValue?.compactMap(PartialDefinition.init)
        var efforts: [String: [String]] = [:]
        for (model, value) in object["modelReasoningEfforts"]?.objectValue ?? [:] {
            if let list = value.arrayValue { efforts[model] = list.compactMap(\.stringValue) }
        }
        modelReasoningEfforts = efforts
        var routing: [String: Bool] = [:]
        for (model, value) in object["responsesApiRouting"]?.objectValue ?? [:] {
            if let flag = value.objectValue?["firstPartyEndpoint"]?.boolValue { routing[model] = flag }
        }
        firstPartyRouting = routing
    }

    /// Whether the composer needs `/api/endpoints/reasoning-capabilities`
    /// for this endpoint: an OpenRouter-backed one whose efforts the admin
    /// did not fix.
    public var usesReasoningCapabilities: Bool {
        defaultParamsEndpoint == ReasoningSettingResolver.openRouter
            && reasoningFormat != "disabled"
            && !hasExplicitReasoningEffort
    }

    var hasExplicitReasoningEffort: Bool {
        paramDefinitions?.contains { $0.key == ReasoningKey.reasoningEffort.rawValue } == true
    }

    /// LibreChat's `getReasoningParamDefinitions`: the endpoint's own
    /// definitions plus the efforts an Azure deployment declares per model.
    func definitions(for model: String) -> [PartialDefinition]? {
        guard let efforts = modelReasoningEfforts[model] else { return paramDefinitions }
        let options = [""] + efforts.filter { !$0.isEmpty }
        return (paramDefinitions ?? []) + [PartialDefinition(key: ReasoningKey.reasoningEffort.rawValue, options: options)]
    }
}

/// One model's entry in the reasoning-capabilities catalog.
public enum ModelReasoning: Equatable, Sendable {
    /// Not known: the endpoint has no catalog, or the model is not listed.
    case unknown
    /// Listed with no effort choice, or the catalog is not loaded.
    case unsupported
    case efforts([String], mandatory: Bool)

    /// LibreChat's `getModelReasoning` over a decoded catalog.
    public static func lookup(_ capabilities: [String: [String: ModelReasoningDTO]]?, endpoint: String, model: String) -> ModelReasoning {
        guard let capabilities else { return .unsupported }
        let models = capabilities[endpoint]
        guard let listed = models?[model] ?? models?[String(model.split(separator: ":").first ?? "")] else {
            return .unknown
        }
        return listed.efforts.isEmpty ? .unsupported : .efforts(listed.efforts, mandatory: listed.mandatory == true)
    }
}

public struct ModelReasoningDTO: Decodable, Equatable, Sendable {
    public var efforts: [String]
    public var mandatory: Bool?
}

public struct ReasoningCapabilitiesDTO: Decodable, Equatable, Sendable {
    public var capabilities: [String: [String: ModelReasoningDTO]]
    public var expiresInMs: Double
}

public enum LibreChatReasoningCapabilitiesAPI {
    public static func capabilities(endpoint: String) -> APIRequest<ReasoningCapabilitiesDTO> {
        APIRequest(
            path: "api/endpoints/reasoning-capabilities",
            queryItems: [URLQueryItem(name: "endpoint", value: endpoint)],
            retryPolicy: .idempotent(maximumAttempts: 2)
        )
    }
}

/// An admin's `paramDefinitions` entry: any field it sets replaces the
/// built-in definition's.
struct PartialDefinition: Equatable, Sendable {
    var key: String
    var type: String?
    var options: [String]?
    var defaultValue: JSONValue?
    var range: ReasoningBudgetRange?

    init(key: String, type: String? = nil, options: [String]? = nil, defaultValue: JSONValue? = nil, range: ReasoningBudgetRange? = nil) {
        self.key = key
        self.type = type
        self.options = options
        self.defaultValue = defaultValue
        self.range = range
    }

    init?(json: JSONValue) {
        guard let object = json.objectValue, let key = object["key"]?.stringValue else { return nil }
        self.key = key
        type = object["type"]?.stringValue
        options = object["options"]?.arrayValue?.compactMap { value -> String? in
            if let string = value.stringValue { return string }
            if let number = value.doubleValue { return number.rounded() == number ? String(Int(number)) : String(number) }
            return nil
        }
        defaultValue = object["default"]
        range = object["range"]?.objectValue.flatMap { range in
            guard let min = range["min"]?.doubleValue, let max = range["max"]?.doubleValue else { return nil }
            return ReasoningBudgetRange(
                min: Int(min),
                max: Int(max),
                step: range["step"]?.doubleValue.map { Int($0) } ?? 1,
                positiveMin: range["positiveMin"]?.doubleValue.map { Int($0) }
            )
        }
    }
}

/// A port of LibreChat's `resolveReasoningSettingForTarget`: which thinking
/// control, if any, the composer offers for an endpoint and model. The server
/// runs the same resolution and refuses anything else.
public enum ReasoningSettingResolver {
    static let openRouter = "openrouter"

    private struct Definition: Equatable {
        var key: ReasoningKey
        var type: String
        var options: [String]?
        var defaultValue: JSONValue?
        var range: ReasoningBudgetRange?
        var labels: [String: String] = [:]
    }

    private static let effortLabels = [
        "": "Auto", "none": "None", "minimal": "Minimal", "low": "Low",
        "medium": "Medium", "high": "High", "xhigh": "Extra High", "max": "Max"
    ]
    private static let openAIEffort = Definition(
        key: .reasoningEffort, type: "enum",
        options: ["", "none", "minimal", "low", "medium", "high", "xhigh", "max"],
        defaultValue: .string(""), labels: effortLabels
    )
    private static let bedrockEffort = Definition(
        key: .reasoningEffort, type: "enum",
        options: ["", "low", "medium", "high"],
        defaultValue: .string(""), labels: ["": "Off", "low": "Low", "medium": "Medium", "high": "High"]
    )
    private static let anthropicBudget = Definition(
        key: .thinkingBudget, type: "number", defaultValue: .number(2000),
        range: ReasoningBudgetRange(min: 1024, max: 200_000, step: 100)
    )
    private static let anthropicEffort = Definition(
        key: .effort, type: "enum",
        options: ["", "low", "medium", "high", "xhigh", "max"],
        defaultValue: .string(""), labels: effortLabels
    )
    private static let googleBudget = Definition(
        key: .thinkingBudget, type: "number",
        range: ReasoningBudgetRange(min: -1, max: 32000, step: 1)
    )
    private static let googleLevel = Definition(
        key: .thinkingLevel, type: "enum",
        options: ["", "minimal", "low", "medium", "high"],
        defaultValue: .string(""), labels: effortLabels
    )

    private static let paramSettings: [String: [Definition]] = {
        var settings: [String: [Definition]] = [
            "openAI": [openAIEffort], "azureOpenAI": [openAIEffort], "custom": [openAIEffort],
            openRouter: [],
            "anthropic": [anthropicBudget, anthropicEffort],
            "bedrock-anthropic": [anthropicBudget, anthropicEffort],
            "bedrock-moonshot": [bedrockEffort], "bedrock-moonshotai": [bedrockEffort], "bedrock-zai": [bedrockEffort],
            "google": [googleBudget, googleLevel]
        ]
        for provider in ["mistral", "cohere", "meta", "ai21", "amazon", "deepseek", "openai"] {
            settings["bedrock-\(provider)"] = []
        }
        return settings
    }()

    /// Agents read the panel's second column, which gives OpenRouter the
    /// OpenAI effort.
    private static let agentParamSettings: [String: [Definition]] = {
        var settings = paramSettings
        settings[openRouter] = [openAIEffort]
        return settings
    }()

    private static let knownReasoningProviders: Set<String> = [
        "openAI", "azureOpenAI", "anthropic", "bedrock",
        "bedrock-anthropic", "bedrock-moonshot", "bedrock-moonshotai", "bedrock-zai"
    ]
    private static let bedrockProviders: Set<String> = [
        "ai21", "amazon", "anthropic", "cohere", "deepseek", "meta", "mistral",
        "moonshot", "moonshotai", "openai", "stability", "zai"
    ]

    public static func resolve(
        endpoint: String,
        model: String?,
        isAgent: Bool,
        config: EndpointReasoningConfig,
        modelReasoning: ModelReasoning = .unknown,
        blockedKeys: Set<String>? = nil
    ) -> ReasoningSetting? {
        guard let model, !model.isEmpty, config.reasoningFormat != "disabled" else { return nil }
        let paramDefinitions = config.definitions(for: model)
        let endpointKey = endpoint
        let combinedKey = "\(endpoint)-\(modelKey(endpoint: endpoint, model: model))"
        let defaultParamsEndpoint = config.defaultParamsEndpoint ?? endpointKey
        let declaresReasoning = paramDefinitions?.contains { ReasoningKey(rawValue: $0.key) != nil } == true

        let hasExplicitCapability = declaresReasoning
            || config.reasoningFormat != nil
            || knownReasoningProviders.contains(defaultParamsEndpoint)
        let usesGenericSettings = endpoint == "custom" || endpoint == openRouter || paramSettings[endpoint] == nil
        if usesGenericSettings, !hasExplicitCapability { return nil }

        let base: [Definition] = if isAgent {
            agentParamSettings[combinedKey] ?? agentParamSettings[defaultParamsEndpoint]
                ?? agentParamSettings[endpointKey] ?? paramSettings[combinedKey]
                ?? paramSettings[defaultParamsEndpoint] ?? paramSettings[endpointKey] ?? []
        } else {
            paramSettings[combinedKey] ?? paramSettings[defaultParamsEndpoint] ?? paramSettings[endpointKey] ?? []
        }

        // An admin-defined effort is authoritative: the catalog never narrows it.
        let effectiveReasoning: ModelReasoning = config.hasExplicitReasoningEffort ? .unknown : modelReasoning
        let overrides = Dictionary(
            (paramDefinitions ?? []).map { ($0.key, $0) },
            uniquingKeysWith: { _, last in last }
        )
        var settings = modelAwareDefaults(
            base,
            endpoint: defaultParamsEndpoint,
            model: model,
            firstPartyRouting: config.firstPartyRouting,
            modelReasoning: effectiveReasoning
        ).map { setting in overrides[setting.key.rawValue].map { merge(setting, $0) } ?? setting }
        for declared in paramDefinitions ?? [] {
            guard let key = ReasoningKey(rawValue: declared.key),
                  !settings.contains(where: { $0.key == key }) else { continue }
            settings.append(merge(Definition(key: key, type: declared.type ?? ""), declared))
        }

        if let explicitKey = paramDefinitions?.lazy.compactMap({ ReasoningKey(rawValue: $0.key) }).first {
            let explicit = settings.first { $0.key == explicitKey }
            if let explicit, blockedKeys?.contains(explicit.key.rawValue) == true { return nil }
            return submittable(explicit)
        }

        let resolutionEndpoint = knownReasoningProviders.contains(defaultParamsEndpoint) ? defaultParamsEndpoint : endpoint
        if resolutionEndpoint == "azureOpenAI", !declaresReasoning { return nil }
        let resolved = reasoningSetting(endpoint: resolutionEndpoint, model: model, settings: settings)
        if let resolved, blockedKeys?.contains(resolved.key.rawValue) == true { return nil }
        return submittable(resolved)
    }

    private static func merge(_ setting: Definition, _ override: PartialDefinition) -> Definition {
        var merged = setting
        if let type = override.type { merged.type = type }
        if let options = override.options { merged.options = options }
        if let defaultValue = override.defaultValue { merged.defaultValue = defaultValue }
        if let range = override.range { merged.range = range }
        return merged
    }

    /// Keeps only levels a `reasoningOverride` can carry. A level key left
    /// with nothing to pick has no control.
    private static func submittable(_ setting: Definition?) -> ReasoningSetting? {
        guard let setting else { return nil }
        var options = setting.options
        if let levels = setting.key.acceptedLevels {
            guard let offered = options else { return nil }
            options = offered.filter(levels.contains)
            if options?.isEmpty == true { return nil }
        } else {
            options = nil
        }
        return ReasoningSetting(
            key: setting.key,
            options: options,
            range: setting.key == .thinkingBudget ? setting.range : nil,
            defaultValue: setting.defaultValue,
            labels: setting.labels
        )
    }

    /// LibreChat's `resolveReasoningSetting`.
    private static func reasoningSetting(endpoint: String, model: String, settings: [Definition]) -> Definition? {
        func find(_ key: ReasoningKey) -> Definition? { settings.first { $0.key == key } }
        if endpoint == "google" {
            if googleThinkingBudgetBounds(model) != nil { return find(.thinkingBudget) }
            if isGeminiHelium(model)
                || matches(model, #"gemini-(?:[3-9]|\d{2,})|gemma-(?:[4-9]|\d{2,})"#, caseInsensitive: true) {
                return find(.thinkingLevel)
            }
            return nil
        }
        let isAnthropic = endpoint == "anthropic" || endpoint == "bedrock-anthropic"
            || (endpoint == "bedrock" && modelKey(endpoint: endpoint, model: model) == "anthropic")
        if isAnthropic {
            if ClaudeFamily.supportsAdaptiveThinking(model) { return find(.effort) }
            if matches(
                model,
                #"claude-3[-.]7|claude-(?:sonnet|opus|haiku)-[4-9]|claude-[4-9](?:[-.][0-9]+)?-(?:sonnet|opus|haiku)"#,
                caseInsensitive: true
            ) {
                return find(.thinkingBudget)
            }
            return nil
        }
        if endpoint == "azureOpenAI" { return find(.reasoningEffort) }
        if endpoint == "openAI" {
            let reasoningModel = #"(?:^|[/._-])(?:o[134](?:[-.]|$)|gpt[-.]?(?:[5-9]|\d{2,})(?:[-.]|$)|gpt[-.]?oss(?:[-.]|$))"#
            return matches(model, reasoningModel, caseInsensitive: true) ? find(.reasoningEffort) : nil
        }
        for key in ReasoningKey.allCases {
            if let setting = find(key) { return setting }
        }
        return nil
    }

    /// The reasoning part of LibreChat's `applyModelAwareDefaults`.
    private static func modelAwareDefaults(
        _ settings: [Definition],
        endpoint: String,
        model: String,
        firstPartyRouting: [String: Bool],
        modelReasoning: ModelReasoning
    ) -> [Definition] {
        let resolved = modelFamilyDefaults(settings, endpoint: endpoint, model: model, firstPartyRouting: firstPartyRouting)
        guard endpoint == openRouter, modelReasoning != .unknown else { return resolved }
        // OpenRouter: only the efforts the provider reports, `none` dropped
        // when reasoning is mandatory; no efforts means no control.
        let supported: [String] = switch modelReasoning {
        case let .efforts(efforts, mandatory):
            efforts.filter {
                (ReasoningKey.reasoningEffort.acceptedLevels ?? []).contains($0) && !(mandatory && $0 == "none")
            }
        default: []
        }
        return resolved.compactMap { setting in
            guard setting.key == .reasoningEffort else { return setting }
            guard !supported.isEmpty else { return nil }
            var narrowed = setting
            narrowed.options = setting.options?.filter { $0.isEmpty || supported.contains($0) }
            return narrowed
        }
    }

    private static func modelFamilyDefaults(
        _ settings: [Definition],
        endpoint: String,
        model: String,
        firstPartyRouting: [String: Bool]
    ) -> [Definition] {
        func mapping(_ key: ReasoningKey, _ change: (inout Definition) -> Void) -> [Definition] {
            settings.map { setting in
                guard setting.key == key else { return setting }
                var changed = setting
                change(&changed)
                return changed
            }
        }
        func removing(_ keys: Set<ReasoningKey>) -> [Definition] { settings.filter { !keys.contains($0.key) } }

        let lastSegment = model.split(separator: "/").last.map(String.init) ?? model
        if matches(lastSegment, #"^grok-4[.-]7(?:$|[-:])"#) {
            return mapping(.reasoningEffort) { $0.options = ["", "low", "medium", "high", "xhigh"] }
        }
        if isGPT6Cyber(model), endpoint == "openAI" {
            return removing([.reasoningEffort])
        }
        if let release = firstMatch(model, #"^gpt-6(?:\.\d+)?-(astra|sol|terra|luna)(?=-|$)"#, caseInsensitive: true) {
            let reasoningOnly = alwaysReasons(release)
                && (firstPartyRouting[model] ?? firstPartyRouting["\(release)-*"] ?? false)
            if reasoningOnly || !release.lowercased().hasSuffix("astra") {
                return mapping(.reasoningEffort) { setting in
                    setting.options = setting.options?.filter {
                        $0 != "minimal" && (!reasoningOnly || $0 != "none")
                    }
                }
            }
        }
        if ClaudeFamily.hasAlwaysOnThinking(model)
            || ClaudeFamily.hasBetweenToolsThinkingFloor(model)
            || ClaudeFamily.hasAdaptiveHaikuThinking(model) {
            return removing([.thinkingBudget])
        }
        guard endpoint == "google" else { return settings }
        let xhigh = supportsGeminiXHighThinking(model)
        let levelsOnly = xhigh || isGeminiCarbon(model)
        return (levelsOnly ? removing([.thinkingBudget]) : settings).map { setting in
            var changed = setting
            if setting.key == .thinkingLevel, levelsOnly {
                changed.options = [""] + (isGeminiHelium(model) ? ["minimal"] : [])
                    + ["low", "medium", "high"] + (xhigh ? ["xhigh"] : [])
            }
            if setting.key == .thinkingBudget, let range = setting.range, let bounds = googleThinkingBudgetBounds(model) {
                changed.range = ReasoningBudgetRange(min: range.min, max: bounds.max, step: range.step, positiveMin: bounds.min)
            }
            return changed
        }
    }

    static func modelKey(endpoint: String, model: String) -> String {
        guard endpoint == "bedrock" else { return model }
        let parts = model.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        let provider = parts.prefix(2).first { bedrockProviders.contains($0) }
        if provider == nil, model.contains("claude") { return "anthropic" }
        return provider ?? parts.first ?? model
    }

    static func googleThinkingBudgetBounds(_ model: String) -> (min: Int, max: Int)? {
        guard matches(model, #"gemini-2\.5"#, caseInsensitive: true) else { return nil }
        if matches(model, #"flash[-_.]?lite"#, caseInsensitive: true) { return (512, 24576) }
        if matches(model, "flash", caseInsensitive: true) { return (0, 24576) }
        if matches(model, "pro", caseInsensitive: true) { return (128, 32768) }
        return nil
    }

    static func supportsGeminiXHighThinking(_ model: String) -> Bool {
        isGeminiHelium(model) || isNativeGemini(model, ["gemini-4-hydrogen", "gemini-4-neon"])
    }

    static func isGeminiHelium(_ model: String) -> Bool {
        isNativeGemini(model, ["gemini-helium"])
    }

    static func isGeminiCarbon(_ model: String) -> Bool {
        isNativeGemini(model, ["gemini-4-carbon"])
    }

    /// Gemini 4 text models take eight output segments in one request.
    static func isGeminiLongDecode(_ model: String) -> Bool {
        let id = model.lowercased().split(separator: "/").last.map(String.init) ?? ""
        return id.hasPrefix("gemini-4-") && !matches(id, #"(?:^|-)(?:image|live|tts|audio)(?:-|$)"#)
    }

    private static func isNativeGemini(_ model: String, _ names: [String]) -> Bool {
        let id = model.lowercased().split(separator: "/").last.map(String.init) ?? ""
        return names.contains { id == $0 || id.hasPrefix("\($0)-") }
    }

    /// GPT-6 releases that cannot turn reasoning off.
    static func alwaysReasons(_ release: String) -> Bool {
        ["gpt-6.2-sol", "gpt-6.2-astra", "gpt-6.3-astra"].contains(release.lowercased())
    }

    static func isGPT6Cyber(_ model: String) -> Bool {
        model == "gpt-6-cyber" || model == "gpt-6.2-cyber"
    }

    static func matches(_ value: String, _ pattern: String, caseInsensitive: Bool = false) -> Bool {
        firstMatch(value, pattern, caseInsensitive: caseInsensitive) != nil
    }

    static func firstMatch(_ value: String, _ pattern: String, caseInsensitive: Bool = false) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: caseInsensitive ? [.caseInsensitive] : []),
              let match = regex.firstMatch(in: value, range: NSRange(value.startIndex..., in: value)),
              let range = Range(match.range, in: value) else { return nil }
        return String(value[range])
    }
}

/// Claude model-family gates, as LibreChat's `bedrock.ts` reads model ids.
enum ClaudeFamily {
    private struct Version { var major: Int; var minor: Int }

    private static func version(_ model: String, family: String) -> Version? {
        for pattern in [
            "claude-\(family)[-.]?(\\d+)(?:[-.](\\d{1,2})(?!\\d))?",
            "claude-(\\d+)(?:[-.](\\d{1,2})(?!\\d))?-\(family)"
        ] {
            guard let regex = try? NSRegularExpression(pattern: pattern),
                  let match = regex.firstMatch(in: model, range: NSRange(model.startIndex..., in: model)),
                  let majorRange = Range(match.range(at: 1), in: model),
                  let major = Int(model[majorRange]) else { continue }
            let minor = Range(match.range(at: 2), in: model).flatMap { Int(model[$0]) } ?? 0
            return Version(major: major, minor: minor)
        }
        return nil
    }

    private static func atLeast(_ model: String, _ family: String, _ major: Int, _ minor: Int) -> Bool {
        guard let version = version(model, family: family) else { return false }
        return version.major > major || (version.major == major && version.minor >= minor)
    }

    static func isMythosClass(_ model: String) -> Bool {
        ReasoningSettingResolver.matches(model, #"claude-(?:fable|mythos)[-.]?\d"#)
    }

    static func hasAlwaysOnThinking(_ model: String) -> Bool {
        atLeast(model, "opus", 5, 5) || atLeast(model, "sonnet", 5, 6) || isMythosClass(model)
    }

    static func hasBetweenToolsThinkingFloor(_ model: String) -> Bool {
        atLeast(model, "sonnet", 5, 5) && !hasAlwaysOnThinking(model)
    }

    static func hasAdaptiveHaikuThinking(_ model: String) -> Bool {
        atLeast(model, "haiku", 5, 5)
    }

    static func supportsAdaptiveThinking(_ model: String) -> Bool {
        atLeast(model, "opus", 4, 6) || atLeast(model, "sonnet", 4, 6)
            || hasAdaptiveHaikuThinking(model) || isMythosClass(model)
    }
}
