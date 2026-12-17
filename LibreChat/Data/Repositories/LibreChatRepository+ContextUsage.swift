import Foundation
import LibreChatDomain
import LibreChatProtocol

extension LibreChatRepository {
    /// Nil until the startup config is read, or when the deployment hid the meter.
    func contextUsageSettings() -> ContextUsageSettings? {
        startupConfiguration.flatMap(LibreChatContextLimits.settings(from:))
    }

    /// The conversation's context limit, resolved as the web's
    /// `useTokenLimits` does. Nil when no source knows it.
    func contextLimit(for conversation: Conversation) async -> Int? {
        guard (try? activeAccountID()) != nil else { return nil }
        let target = conversation.target
        var agent: JSONValue?
        var agentResolved = true
        if target?.endpoint == "agents", let agentID = target?.agentID, !agentID.isEmpty {
            agent = try? await runtime.restClient.send(LibreChatAgentToolsAPI.agent(id: AgentID(rawValue: agentID)))
            agentResolved = agent != nil
        }
        let endpoints = try? await runtime.restClient.send(LibreChatAgentToolsAPI.endpoints())
        let selection = LibreChatContextLimits.selection(
            target: target,
            conversationModel: conversation.model,
            conversationMaxContextTokens: conversation.effectiveContextTokens,
            agent: agent,
            startup: startupConfiguration,
            endpointsConfig: endpoints
        )
        var limit = selection.maxContextTokens
        // The web waits for the agent before reading the token config.
        if limit == nil, agentResolved, !selection.endpoint.isEmpty,
           let config = try? await runtime.restClient.send(LibreChatContextLimits.tokenConfig(endpoint: selection.endpoint)) {
            limit = LibreChatContextLimits.context(in: config, selection: selection)
        }
        return limit.map { normalizeTokenCount($0) }.flatMap { $0 > 0 ? $0 : nil }
    }
}
