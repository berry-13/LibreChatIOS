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
            blockedKeys: Self.specLockedReasoningKeys(startup: startup, spec: target.spec)
        )
    }

    /// With model specs enforced, a key the spec's preset sets cannot be
    /// overridden; a spec the config hides may set any of them.
    static func specLockedReasoningKeys(startup: StartupConfigDTO, spec: String?) -> Set<String>? {
        let specs = startup.modelSpecs?.objectValue
        guard specs?["enforce"]?.boolValue == true else { return nil }
        let entry = specs?["list"]?.arrayValue?.first { $0["name"]?.stringValue == spec }
        if let preset = entry?["preset"]?.objectValue {
            return Set(preset.keys)
        }
        guard let spec, !spec.isEmpty else { return nil }
        return Set(ReasoningKey.allCases.map(\.rawValue))
    }
}
