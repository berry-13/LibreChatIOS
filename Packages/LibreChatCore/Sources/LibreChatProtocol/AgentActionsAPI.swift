import Foundation
import LibreChatDomain

/// The agent action routes: `GET /api/agents/actions`,
/// `POST /api/agents/actions/:agentId` and
/// `DELETE /api/agents/actions/:agentId/:actionId`.
public enum LibreChatAgentActionsAPI {
    /// Every action on the agents the user can edit.
    public static func list() -> APIRequest<JSONValue> {
        APIRequest(path: "api/agents/actions", pathComponents: ["api", "agents", "actions"])
    }

    private struct SaveBody: Encodable, Sendable {
        let action_id: String?
        let metadata: JSONValue
        let functions: [OpenAPIValue]

        func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encodeIfPresent(action_id, forKey: .action_id)
            try container.encode(metadata, forKey: .metadata)
            try container.encode(functions, forKey: .functions)
        }

        enum CodingKeys: String, CodingKey {
            case action_id, metadata, functions
        }
    }

    /// Creates the action, or updates it when `actionID` is set. Answers `[agent, action]`.
    public static func save(
        agentID: AgentID,
        actionID: String?,
        metadata: [String: JSONValue],
        functions: [OpenAPIValue]
    ) throws -> APIRequest<JSONValue> {
        try APIRequest(
            path: "api/agents/actions/\(agentID.rawValue)",
            pathComponents: ["api", "agents", "actions", agentID.rawValue],
            body: SaveBody(action_id: actionID, metadata: .object(metadata), functions: functions)
        )
    }

    public static func delete(agentID: AgentID, actionID: String) -> APIRequest<EmptyResponse> {
        APIRequest(
            method: .delete,
            path: "api/agents/actions/\(agentID.rawValue)/\(actionID)",
            pathComponents: ["api", "agents", "actions", agentID.rawValue, actionID],
            retryPolicy: .never
        )
    }
}

/// A saved action, as `GET /api/agents/actions` lists it.
public struct AgentAction: Identifiable, Equatable, Sendable {
    public let id: String
    public let agentID: String
    /// The stored metadata, which a save spreads and updates as the web does.
    public let metadata: [String: JSONValue]
    /// How many paths the saved spec declares.
    public let endpointCount: Int

    public var domain: String? { metadata["domain"]?.stringValue }
    public var rawSpec: String { metadata["raw_spec"]?.stringValue ?? "" }
    /// The web lists an action under its domain.
    public var name: String { domain ?? id }
    public var auth: [String: JSONValue]? { metadata["auth"]?.objectValue }
}

/// The action's authentication, as the web's `ActionAuthForm` holds it.
public struct AgentActionAuthForm: Equatable, Sendable {
    public enum AuthType: String, CaseIterable, Sendable {
        case none
        case serviceHTTP = "service_http"
        case oauth
    }

    public enum AuthorizationType: String, CaseIterable, Sendable {
        case basic
        case bearer
        case custom
    }

    public enum TokenExchangeMethod: String, CaseIterable, Sendable {
        case defaultPost = "default_post"
        case basicAuthHeader = "basic_auth_header"
    }

    public var type: AuthType = .none
    /// Set when the user confirms the authentication sheet; until then a save
    /// leaves the stored credentials out, as on the web.
    public var savedAuthFields = false
    public var apiKey = ""
    public var authorizationType: AuthorizationType = .basic
    public var customAuthHeader = ""
    public var oauthClientID = ""
    public var oauthClientSecret = ""
    public var authorizationURL = ""
    public var clientURL = ""
    public var scope = ""
    public var tokenExchangeMethod: TokenExchangeMethod = .defaultPost

    public init() {}

    /// The web's form reset for an existing action. The custom header name is
    /// not restored there either.
    public init(action: AgentAction?) {
        guard let action, let auth = action.auth else { return }
        let metadata = action.metadata
        type = auth["type"]?.stringValue.flatMap { $0.isEmpty ? nil : AuthType(rawValue: $0) } ?? .none
        apiKey = metadata["api_key"]?.stringValue ?? ""
        authorizationType = auth["authorization_type"]?.stringValue.flatMap(AuthorizationType.init(rawValue:)) ?? .basic
        oauthClientID = metadata["oauth_client_id"]?.stringValue ?? ""
        oauthClientSecret = metadata["oauth_client_secret"]?.stringValue ?? ""
        authorizationURL = auth["authorization_url"]?.stringValue ?? ""
        clientURL = auth["client_url"]?.stringValue ?? ""
        scope = auth["scope"]?.stringValue ?? ""
        tokenExchangeMethod = auth["token_exchange_method"]?.stringValue.flatMap(TokenExchangeMethod.init(rawValue:)) ?? .defaultPost
    }

    /// The web's required fields for the chosen method.
    public var isComplete: Bool {
        switch type {
        case .none:
            return true
        case .serviceHTTP:
            return !apiKey.isEmpty && (authorizationType != .custom || !customAuthHeader.isEmpty)
        case .oauth:
            return !authorizationURL.isEmpty && !clientURL.isEmpty && !scope.isEmpty
        }
    }
}

extension LibreChatAgentActions {
    public static func actions(from value: JSONValue, agentID: AgentID) -> [AgentAction] {
        (value.arrayValue ?? []).compactMap { entry in
            guard let object = entry.objectValue,
                  object["agent_id"]?.stringValue == agentID.rawValue,
                  let id = object["action_id"]?.stringValue, !id.isEmpty
            else { return nil }
            return action(from: object, id: id)
        }
    }

    /// The `[agent, action]` answer to a save.
    public static func saved(from value: JSONValue) -> (tools: [String], action: AgentAction?) {
        let pair = value.arrayValue ?? []
        let tools = pair.first.map(LibreChatAgentTools.tools(fromAgent:)) ?? []
        guard let object = pair.dropFirst().first?.objectValue,
              let id = object["action_id"]?.stringValue, !id.isEmpty
        else { return (tools, nil) }
        return (tools, action(from: object, id: id))
    }

    private static func action(from object: [String: JSONValue], id: String) -> AgentAction {
        let paths = object["settings"]?.objectValue?["paths"]?.objectValue
        return AgentAction(
            id: id,
            agentID: object["agent_id"]?.stringValue ?? "",
            metadata: object["metadata"]?.objectValue ?? [:],
            endpointCount: paths?.count ?? 0
        )
    }

    public enum SaveError: Error, Equatable {
        case invalidDomain
    }

    /// The metadata the web's `saveAction` sends: the stored metadata with the
    /// new spec, the first operation's `protocol//hostname`, and the
    /// credentials only when the authentication sheet was confirmed.
    public static func saveMetadata(
        existing: AgentAction?,
        rawSpec: String,
        operations: [ActionOperation],
        auth: AgentActionAuthForm
    ) throws -> [String: JSONValue] {
        guard let first = operations.first,
              let url = URL(string: first.domain), let scheme = url.scheme,
              let host = url.host(percentEncoded: true), !host.isEmpty
        else { throw SaveError.invalidDomain }

        var metadata = existing?.metadata ?? [:]
        metadata["raw_spec"] = .string(rawSpec)
        let hostname = host.contains(":") ? "[\(host)]" : host
        metadata["domain"] = .string("\(scheme.lowercased())://\(hostname.lowercased())")

        func removeSensitiveFields() {
            for key in ["auth", "api_key", "oauth_client_id", "oauth_client_secret"] {
                metadata.removeValue(forKey: key)
            }
        }

        switch (auth.savedAuthFields, auth.type) {
        case (true, .serviceHTTP):
            metadata["api_key"] = .string(auth.apiKey)
            metadata["auth"] = .object([
                "type": .string(auth.type.rawValue),
                "authorization_type": .string(auth.authorizationType.rawValue),
                "custom_auth_header": .string(auth.customAuthHeader),
            ])
        case (true, .oauth):
            metadata["auth"] = .object([
                "type": .string(auth.type.rawValue),
                "authorization_url": .string(auth.authorizationURL),
                "client_url": .string(auth.clientURL),
                "scope": .string(auth.scope),
                "token_exchange_method": .string(auth.tokenExchangeMethod.rawValue),
            ])
            metadata["oauth_client_id"] = .string(auth.oauthClientID)
            metadata["oauth_client_secret"] = .string(auth.oauthClientSecret)
        case (true, .none):
            removeSensitiveFields()
            metadata["auth"] = .object(["type": .string(auth.type.rawValue)])
        case (false, _):
            removeSensitiveFields()
        }
        return metadata
    }

    /// Whether the deployment lets agents use actions (`agents.capabilities`).
    public static func actionsEnabled(endpoints: JSONValue) -> Bool {
        (endpoints.objectValue?["agents"]?.objectValue?["capabilities"]?.arrayValue ?? [])
            .contains(.string("actions"))
    }
}
