import Foundation
import LibreChatDomain

/// The agent builder's tool routes: the tool catalog (`GET /api/agents/tools`),
/// a user's tool credentials (`POST /api/user/plugins`) and the agent's
/// `tools` list (`PATCH /api/agents/:id`).
public enum LibreChatAgentToolsAPI {
    public static func catalog() -> APIRequest<JSONValue> {
        APIRequest(path: "api/agents/tools", pathComponents: ["api", "agents", "tools"])
    }

    /// The editor's view of the agent, which includes its full `tools`.
    public static func agent(id: AgentID) -> APIRequest<JSONValue> {
        APIRequest(
            path: "api/agents/\(id.rawValue)/expanded",
            pathComponents: ["api", "agents", id.rawValue, "expanded"]
        )
    }

    public static func updateTools(agentID: AgentID, tools: [String]) throws -> APIRequest<JSONValue> {
        try APIRequest(
            method: .patch,
            path: "api/agents/\(agentID.rawValue)",
            pathComponents: ["api", "agents", agentID.rawValue],
            body: JSONValue.object(["tools": .array(tools.map(JSONValue.string))])
        )
    }

    /// Saves the user's own credentials for a tool, as the web's tool
    /// credentials form does for agent tools.
    public static func saveCredentials(pluginKey: String, values: [String: String]) throws -> APIRequest<JSONValue> {
        try APIRequest(
            method: .post,
            path: "api/user/plugins",
            pathComponents: ["api", "user", "plugins"],
            body: JSONValue.object([
                "pluginKey": .string(pluginKey),
                "action": .string("install"),
                "auth": .object(values.mapValues(JSONValue.string)),
                "isEntityTool": .bool(true),
            ])
        )
    }
}

public enum LibreChatAgentTools {
    /// The catalog entries, in server order, skipping malformed ones.
    public static func plugins(from value: JSONValue, baseURL: URL? = nil) -> [AgentToolPlugin] {
        var seen = Set<String>()
        return (value.arrayValue ?? []).compactMap { entry -> AgentToolPlugin? in
            guard let object = entry.objectValue,
                  let key = object["pluginKey"]?.stringValue?.trimmingCharacters(in: .whitespaces), !key.isEmpty,
                  seen.insert(key).inserted else { return nil }
            let name = object["name"]?.stringValue?.trimmingCharacters(in: .whitespaces)
            let fields = (object["authConfig"]?.arrayValue ?? []).compactMap { field -> AgentToolAuthField? in
                guard let field = field.objectValue,
                      let fieldKey = field["authField"]?.stringValue, !fieldKey.isEmpty else { return nil }
                return AgentToolAuthField(
                    key: fieldKey,
                    label: field["label"]?.stringValue ?? fieldKey,
                    detail: field["description"]?.stringValue,
                    isOptional: field["optional"]?.boolValue == true
                )
            }
            return AgentToolPlugin(
                key: key,
                name: (name?.isEmpty == false ? name : nil) ?? key,
                detail: object["description"]?.stringValue,
                iconURL: iconURL(object["icon"]?.stringValue, baseURL: baseURL),
                authFields: fields,
                isAuthenticated: object["authenticated"]?.boolValue == true
            )
        }
    }

    /// The `tools` of an expanded agent.
    public static func tools(fromAgent value: JSONValue) -> [String] {
        (value.objectValue?["tools"]?.arrayValue ?? []).compactMap(\.stringValue)
    }

    private static func iconURL(_ raw: String?, baseURL: URL?) -> URL? {
        guard let raw = raw?.trimmingCharacters(in: .whitespaces), !raw.isEmpty else { return nil }
        if let url = URL(string: raw), let scheme = url.scheme?.lowercased() {
            return scheme == "https" || scheme == "http" ? url : nil
        }
        guard raw.hasPrefix("/"), let baseURL else { return nil }
        return URL(string: raw, relativeTo: baseURL)?.absoluteURL
    }
}
