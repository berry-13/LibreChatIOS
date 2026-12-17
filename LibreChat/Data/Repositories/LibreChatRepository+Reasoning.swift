import Foundation
import LibreChatDomain
import LibreChatProtocol

extension LibreChatRepository {
    /// Resolves the composer's thinking control the way the web composer
    /// does: only with `interface.parameters` on, for the endpoint and model
    /// the turn runs on (a saved agent's own), minus any key an enforced
    /// model spec fixes.
    func thinkingSetting(for target: ConversationTarget) async throws -> ReasoningSetting? {
        _ = try activeAccountID()
        let startup: StartupConfigDTO
        if let cached = startupConfiguration {
            startup = cached
        } else {
            startup = try await runtime.restClient.send(APIRequest<StartupConfigDTO>(
                path: "api/config",
                retryPolicy: .idempotent(maximumAttempts: 2)
            ))
        }
        guard startup.interface?["parameters"]?.boolValue == true else { return nil }

        let endpoints = try await runtime.restClient.send(APIRequest<JSONValue>(
            path: "api/endpoints",
            retryPolicy: .idempotent(maximumAttempts: 2)
        ))
        let isAgent = (target.endpointType ?? target.endpoint) == "agents"
        let provider: String
        let model: String?
        if isAgent {
            guard let agentID = target.agentID, !agentID.isEmpty, !agentID.contains("__") else { return nil }
            let agent = try await agent(id: AgentID(rawValue: agentID))
            guard let agentProvider = agent.provider, !agentProvider.isEmpty else { return nil }
            provider = agentProvider
            model = agent.model
        } else {
            provider = target.endpoint
            model = target.model
        }
        guard let model, !model.isEmpty else { return nil }

        let config = EndpointReasoningConfig(json: endpoints[provider])
        var modelReasoning = ModelReasoning.unknown
        if config.usesReasoningCapabilities {
            // Without the catalog nothing is offered, so a pick the provider
            // would refuse is never staged.
            let catalog = try? await runtime.restClient.send(
                LibreChatReasoningCapabilitiesAPI.capabilities(endpoint: provider)
            )
            modelReasoning = ModelReasoning.lookup(catalog?.capabilities, endpoint: provider, model: model)
        }
        return ReasoningSettingResolver.resolve(
            endpoint: config.type ?? provider,
            model: model,
            isAgent: isAgent,
            config: config,
            modelReasoning: modelReasoning,
            blockedKeys: ChatParameterPolicy.exclusions(
                startup: startup, endpoint: provider,
                provider: config.defaultParamsEndpoint ?? config.type ?? provider, model: model, spec: target.spec
            )
        )
    }
}

extension LibreChatRepository {
    func offersChatParameters(for target: ConversationTarget) -> Bool {
        startupConfiguration?.interface?["parameters"]?.boolValue == true
            && target.model?.isEmpty == false && target.agentID == nil && target.assistantID == nil
            && !["agents", "assistants", "azureAssistants"].contains(target.endpointType ?? target.endpoint)
    }

    /// Read the authenticated deployment policy again before committing
    /// settings. A picker opened before a policy change cannot bypass it.
    func parameterPolicy(for target: ConversationTarget) async throws -> ChatParameterPolicy {
        let account = try activeAccountID()
        let server = profile.id
        async let config = runtime.restClient.send(APIRequest<StartupConfigDTO>(path: "api/config"))
        async let catalog = runtime.restClient.send(APIRequest<JSONValue>(path: "api/endpoints"))
        let (startup, endpoints) = try await (config, catalog)
        guard let endpoint = endpoints[target.endpoint], endpoint.objectValue != nil else {
            throw LibreChatProtocolError.unsupported("This model provider is no longer available.")
        }
        let settings = EndpointReasoningConfig(json: endpoint)
        var reasoning = ModelReasoning.unknown
        if settings.usesReasoningCapabilities, let model = target.model {
            let response = try? await runtime.restClient.send(
                LibreChatReasoningCapabilitiesAPI.capabilities(endpoint: target.endpoint)
            )
            reasoning = ModelReasoning.lookup(response?.capabilities, endpoint: target.endpoint, model: model)
        }
        var webSearch = false
        if let role = activeUserRole, !role.isEmpty {
            let access = try? await runtime.restClient.send(LibreChatRolesAPI.get(roleName: role))
            webSearch = access?.permissions?.webSearch?.use == true
        }
        guard accountID == account, profile.id == server else { throw CancellationError() }
        return ChatParameterPolicy(
            target: target, startup: startup, endpoint: endpoint, reasoning: reasoning,
            webSearchAllowed: webSearch
        )
    }

    func generationParameters(
        for target: ConversationTarget, requested: LibreChatDomain.Conversation,
        current: LibreChatDomain.Conversation
    ) async throws -> (prefix: String?, values: ChatParameters) {
        let edits = requested.parameterEdits
        // Presets supply initial values, while instructions stay on the
        // reviewed target even for providers that expose a separate system field.
        let preset = current.id.isLocalDraft && current.savedParameters != nil
        guard edits != nil || preset || (current.savedParameters != nil && offersChatParameters(for: target)) else {
            return (target.promptPrefix, [:])
        }
        if edits != nil, requested.target?.hasSameParameterTarget(as: target) != true {
            throw LibreChatProtocolError.unsupported("The model changed. Review its parameters before sending.")
        }
        let policy = try await parameterPolicy(for: target)
        let values = edits ?? current.savedParameters ?? [:]
        var filtered = policy.filtered(values)
        if (edits != nil || preset) && filtered.keys != values.keys {
            throw LibreChatProtocolError.unsupported("Model settings changed. Review parameters before sending.")
        }
        var prefix = target.promptPrefix
        if edits != nil && policy.fields.contains(where: { $0.id == "promptPrefix" }) {
            if case let .text(value) = filtered.removeValue(forKey: "promptPrefix") {
                prefix = value
            } else {
                prefix = nil
            }
        }
        return (prefix, filtered)
    }
}
