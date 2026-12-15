import Foundation
import LibreChatDomain

/// The composer's code approval mode: what the deployment publishes, how a
/// saved agent routes code, and `POST /api/convos/:id/code-approval-mode`.
public enum LibreChatCodeApprovalAPI {
    /// `endpoints.agents.statefulCodeSessions` from `GET /api/endpoints`.
    public static func config(endpoints: JSONValue?) -> CodeSessionsConfig? {
        guard let value = endpoints?.objectValue?["agents"]?.objectValue?["statefulCodeSessions"],
              let data = try? JSONEncoder().encode(value) else { return nil }
        return try? JSONDecoder().decode(CodeSessionsConfig.self, from: data)
    }

    /// `endpoints.agents.capabilities`; nil when the endpoint does not say.
    public static func capabilities(endpoints: JSONValue?) -> [String]? {
        endpoints?.objectValue?["agents"]?.objectValue?["capabilities"]?.arrayValue?.compactMap(\.stringValue)
    }

    /// The routing fields of a saved agent document.
    public static func routingAgent(_ agent: JSONValue?) -> CodeRoutingAgent? {
        guard let object = agent?.objectValue, let id = object["id"]?.stringValue, !id.isEmpty else { return nil }
        func strings(_ value: JSONValue?) -> [String] {
            if let single = value?.stringValue { return [single] }
            return value?.arrayValue?.compactMap(\.stringValue) ?? []
        }
        let edges = object["edges"]?.arrayValue?.flatMap { edge in
            strings(edge.objectValue?["from"]) + strings(edge.objectValue?["to"])
        } ?? []
        let subagents = object["subagents"]?.objectValue.map { config in
            CodeRoutingAgent.Subagents(
                enabled: config["enabled"]?.boolValue,
                graphsEnabled: config["graphsEnabled"]?.boolValue,
                agentIds: strings(config["agent_ids"]),
                graphs: config["graphs"]?.arrayValue?.map { strings($0.objectValue?["agent_ids"]) } ?? []
            )
        }
        let tools = object["tools"]?.arrayValue?.compactMap { $0.stringValue ?? $0.objectValue?["tool"]?.stringValue } ?? []
        return CodeRoutingAgent(
            id: id,
            name: object["name"]?.stringValue,
            statefulCodeSessions: object["stateful_code_sessions"]?.boolValue == true,
            tools: tools,
            codeEnvironmentId: object["code_environment_id"]?.stringValue,
            codeEnvironmentIds: object["code_environment_ids"]?.arrayValue?.compactMap(\.stringValue),
            codeWorkspaceId: object["code_workspace_id"]?.stringValue,
            codeAdditionalWorkspaceIds: object["code_additional_workspace_ids"]?.arrayValue?.compactMap(\.stringValue),
            edgeAgentIds: edges,
            agentIds: strings(object["agent_ids"]),
            subagents: subagents
        )
    }

    /// Every agent a routing agent links to, for the next round of lookups.
    public static func linkedAgentIds(_ agent: CodeRoutingAgent) -> [String] {
        agent.edgeAgentIds + agent.agentIds + (agent.subagents?.agentIds ?? []) + (agent.subagents?.graphs.flatMap { $0 } ?? [])
    }

    /// An agent as any reader of it sees it (`GET /api/agents/:id`).
    public static func agent(id: String) -> APIRequest<JSONValue> {
        APIRequest(path: "api/agents/\(id)", pathComponents: ["api", "agents", id])
    }

    /// Stores the chat's mode at once, so a response already running follows it.
    public static func setMode(conversationID: String, mode: CodeApprovalMode) throws -> APIRequest<EmptyResponse> {
        try APIRequest(
            method: .post,
            path: "api/convos/\(conversationID)/code-approval-mode",
            pathComponents: ["api", "convos", conversationID, "code-approval-mode"],
            body: ["mode": mode.rawValue]
        )
    }
}
