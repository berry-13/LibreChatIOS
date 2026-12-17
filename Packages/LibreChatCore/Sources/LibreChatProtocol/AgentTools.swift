import Foundation
import LibreChatDomain

/// The agent builder's tool routes: the tool catalog (`GET /api/agents/tools`),
/// a user's tool credentials (`POST /api/user/plugins`) and the agent's
/// `tools` list (`PATCH /api/agents/:id`).
public enum LibreChatAgentToolsAPI {
    public static func mcpTools() -> APIRequest<JSONValue> {
        APIRequest(path: "api/mcp/tools")
    }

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

    public static func updateTools(
        agentID: AgentID, tools: [String], artifacts: String? = nil,
        collaboration: [String: JSONValue] = [:]
    ) throws -> APIRequest<JSONValue> {
        var body = collaboration.filter { $0.key == "subagents" || $0.key == "edges" }
        body["tools"] = .array(tools.map(JSONValue.string))
        if let artifacts { body["artifacts"] = .string(artifacts) }
        return try APIRequest(
            method: .patch,
            path: "api/agents/\(agentID.rawValue)",
            pathComponents: ["api", "agents", agentID.rawValue],
            body: JSONValue.object(body)
        )
    }

    public static func toolFavorites() -> APIRequest<JSONValue> {
        APIRequest(
            path: "api/user/settings/favorites/tools",
            pathComponents: ["api", "user", "settings", "favorites", "tools"]
        )
    }

    public static func setToolFavorite(_ favorite: ToolFavorite, isFavorite: Bool) -> APIRequest<JSONValue> {
        APIRequest(
            method: isFavorite ? .put : .delete,
            path: "api/user/settings/favorites/tools/\(favorite.kind.rawValue)/\(favorite.itemID)",
            pathComponents: ["api", "user", "settings", "favorites", "tools", favorite.kind.rawValue, favorite.itemID]
        )
    }

    /// The deployment's endpoint config; `agents.capabilities` lists the
    /// built-ins agents may use.
    public static func endpoints() -> APIRequest<JSONValue> {
        APIRequest(path: "api/endpoints", pathComponents: ["api", "endpoints"])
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

    /// The editable tool state of an expanded agent.
    public static func selection(fromAgent value: JSONValue) -> AgentToolSelection {
        let object = value.objectValue ?? [:]
        let resources = object["tool_resources"]?.objectValue
        func fileCount(_ resource: String, _ listKey: String) -> Int {
            if let files = object[listKey]?.arrayValue { return files.count }
            return resources?[resource]?.objectValue?["file_ids"]?.arrayValue?.count ?? 0
        }
        return AgentToolSelection(
            tools: tools(fromAgent: value),
            artifacts: object["artifacts"]?.stringValue ?? "",
            codeFileCount: fileCount("execute_code", "code_files"),
            searchFileCount: fileCount("file_search", "knowledge_files")
        )
    }

    /// The built-ins the deployment enables (`agents.capabilities`) and the
    /// user's role permits, as the web's tool catalog offers them.
    public static func availableCapabilities(endpoints: JSONValue, role: JSONValue?) -> [AgentCapability] {
        let enabled = Set((endpoints.objectValue?["agents"]?.objectValue?["capabilities"]?.arrayValue ?? [])
            .compactMap(\.stringValue))
        let permissions = role?.objectValue?["permissions"]?.objectValue ?? [:]
        return AgentCapability.allCases.filter { capability in
            guard enabled.contains(capability.rawValue) else { return false }
            guard let permission = capability.rolePermission else { return true }
            return permissions[permission]?.objectValue?["USE"]?.boolValue == true
        }
    }

    public static func toolFavorites(from value: JSONValue) -> Set<ToolFavorite> {
        Set((value.arrayValue ?? []).compactMap { entry in
            guard let object = entry.objectValue,
                  let kind = object["itemType"]?.stringValue.flatMap(ToolFavorite.Kind.init(rawValue:)),
                  let id = object["itemId"]?.stringValue, !id.isEmpty else { return nil }
            return ToolFavorite(kind: kind, itemID: id)
        })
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


/// The marketplace exposes configured servers only. A failed catalog read
/// cannot be treated as an empty catalog, which would grant every tool.
public struct AgentMCPGroup: Identifiable, Sendable {
    public let connection: MCPConnection
    public let tools: [AgentToolPlugin]
    public let ready: Bool
    public var id: String { connection.name.rawValue }

    public static func groups(
        servers: LibreChatMCPServersDTO, statuses: LibreChatMCPConnectionStatusesDTO, catalog: JSONValue
    ) throws -> [AgentMCPGroup] {
        guard let entries = catalog.objectValue?["servers"]?.objectValue else {
            throw LibreChatProtocolError.invalidResponse
        }
        let connections = try LibreChatMCPMapper.catalog(servers: servers, statuses: statuses).connections
        let names = AgentMCPToolSet(names: connections.map { $0.name.rawValue })
        return connections.compactMap { connection in
            let name = connection.name.rawValue
            guard let config = servers.servers[name] else { return nil }
            let status = statuses.connectionStatus[name]
            let scoped = config.requestScoped == true
            let configured = status?.configurationState != "needs_configuration" &&
                (!scoped || connection.customVariables.isEmpty || status?.configurationState == "configured")
            let authorized = ["authorized", "not_required"].contains(status?.authorizationState ?? "")
            let raw = entries[name]?.objectValue?["tools"]
            let tools = raw.map { LibreChatAgentTools.plugins(from: $0) } ?? []
            let valid = raw?.arrayValue?.count == tools.count &&
                tools.allSatisfy { names.owner(of: $0.key) == name }
            return AgentMCPGroup(
                connection: connection, tools: scoped ? [] : tools,
                ready: valid && configured && !connection.inspectionFailed &&
                    entries[name]?.objectValue?["authorizationState"]?.stringValue != "reauth_required" &&
                    (status?.connectionState == "connected" || (scoped && authorized))
            )
        }
    }
}
