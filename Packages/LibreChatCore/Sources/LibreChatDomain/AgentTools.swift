import Foundation

/// One credential field a tool declares (`authConfig`).
public struct AgentToolAuthField: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var key: String
    public var label: String
    public var detail: String?
    public var isOptional: Bool

    public var id: String { key }

    public init(key: String, label: String, detail: String? = nil, isOptional: Bool = false) {
        self.key = key
        self.label = label
        self.detail = detail
        self.isOptional = isOptional
    }
}

/// A tool from `GET /api/agents/tools` an agent can carry in its `tools`.
public struct AgentToolPlugin: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var key: String
    public var name: String
    public var detail: String?
    public var iconURL: URL?
    public var authFields: [AgentToolAuthField]
    /// The deployment already supplies the credentials.
    public var isAuthenticated: Bool

    public var id: String { key }

    public init(
        key: String,
        name: String,
        detail: String? = nil,
        iconURL: URL? = nil,
        authFields: [AgentToolAuthField] = [],
        isAuthenticated: Bool = false
    ) {
        self.key = key
        self.name = name
        self.detail = detail
        self.iconURL = iconURL
        self.authFields = authFields
        self.isAuthenticated = isAuthenticated
    }

    /// The web's `pluginNeedsAuth`: declared fields and no deployment auth.
    public var needsSetup: Bool { !authFields.isEmpty && !isAuthenticated }
}

/// The built-in capabilities the agent builder toggles, in the web's order.
public enum AgentCapability: String, CaseIterable, Identifiable, Sendable {
    case executeCode = "execute_code"
    case webSearch = "web_search"
    case artifacts
    case fileSearch = "file_search"

    public var id: String { rawValue }

    /// The role permission the web requires before offering it.
    public var rolePermission: String? {
        switch self {
        case .executeCode: "RUN_CODE"
        case .webSearch: "WEB_SEARCH"
        case .fileSearch: "FILE_SEARCH"
        case .artifacts: nil
        }
    }
}

/// The tool list of an agent being edited. Entries this editor does not
/// manage are carried through untouched.
public struct AgentToolSelection: Equatable, Sendable {
    public static let defaultArtifactsMode = "default"

    public private(set) var tools: [String]
    /// The agent's `artifacts` mode; empty is off.
    public private(set) var artifacts: String
    public let codeFileCount: Int
    public let searchFileCount: Int

    public init(tools: [String], artifacts: String = "", codeFileCount: Int = 0, searchFileCount: Int = 0) {
        var seen = Set<String>()
        self.tools = tools.filter { seen.insert($0).inserted }
        self.artifacts = artifacts
        self.codeFileCount = codeFileCount
        self.searchFileCount = searchFileCount
    }

    public func contains(_ key: String) -> Bool { tools.contains(key) }

    /// An OpenAPI action tool (`operationId_action_domain`), told apart from
    /// an MCP tool whose name happens to contain `_action_`, as the web's `isActionTool` does.
    public static func isActionTool(_ name: String) -> Bool {
        guard let action = name.range(of: "_action_") else { return false }
        guard let mcp = name.range(of: "_mcp_") else { return true }
        return mcp.lowerBound < action.lowerBound
    }

    /// After an action is saved or deleted the server owns the action tools:
    /// unsaved choices for every other tool stay, as the web's
    /// `mergeDirtyToolsWithServerActions` keeps them.
    public func rebasingActions(onto serverTools: [String], servers: AgentMCPToolSet? = nil) -> AgentToolSelection {
        func isAction(_ key: String) -> Bool {
            servers?.owner(of: key) == nil && Self.isActionTool(key)
        }
        var copy = self
        copy.tools = tools.filter { !isAction($0) }
        for tool in serverTools where isAction(tool) && !copy.tools.contains(tool) {
            copy.tools.append(tool)
        }
        return copy
    }

    /// File uploads commit separately. Apply only pending tool edits over
    /// the fresh selection, including its new file-backed capability locks.
    public func rebasingFileChanges(from original: Self, onto updated: Self) -> Self {
        var result = updated
        for key in original.tools where !contains(key) { result.remove(key) }
        for key in tools where !original.contains(key) { result.add(key) }
        if artifacts != original.artifacts { result.artifacts = artifacts }
        return result
    }

    public mutating func add(_ key: String) {
        if !tools.contains(key) { tools.append(key) }
    }

    public mutating func remove(_ key: String) {
        tools.removeAll { $0 == key }
    }

    /// File-backed capabilities stay on while the agent has their files,
    /// as the web resolves them on save.
    public func isEnabled(_ capability: AgentCapability) -> Bool {
        switch capability {
        case .artifacts: !artifacts.isEmpty
        case .executeCode: contains(capability.rawValue) || codeFileCount > 0
        case .fileSearch: contains(capability.rawValue) || searchFileCount > 0
        case .webSearch: contains(capability.rawValue)
        }
    }

    /// The web makes the user remove the files before turning these off.
    public func canDisable(_ capability: AgentCapability) -> Bool {
        switch capability {
        case .executeCode: codeFileCount == 0
        case .fileSearch: searchFileCount == 0
        case .artifacts, .webSearch: true
        }
    }

    /// The list to save: an agent with code or search files keeps that
    /// capability's tool, as the web's `resolveCapabilityTools` adds it.
    public var resolvedTools: [String] {
        var result = tools
        for capability in [AgentCapability.fileSearch, .executeCode] where isEnabled(capability) {
            if !result.contains(capability.rawValue) { result.append(capability.rawValue) }
        }
        return result
    }

    public mutating func set(_ capability: AgentCapability, enabled: Bool) {
        if capability == .artifacts {
            artifacts = enabled ? Self.defaultArtifactsMode : ""
            return
        }
        guard enabled || canDisable(capability) else { return }
        if enabled { add(capability.rawValue) } else { remove(capability.rawValue) }
    }
}

/// A marketplace item the user starred (`/api/user/settings/favorites/tools`).
public struct ToolFavorite: Codable, Equatable, Hashable, Sendable {
    public enum Kind: String, Codable, Sendable {
        case builtin, tool, mcp, skill
    }

    public var kind: Kind
    public var itemID: String

    public init(kind: Kind, itemID: String) {
        self.kind = kind
        self.itemID = itemID
    }
}

/// Resolve a persisted MCP entry once across the whole catalog. Names can
/// contain the delimiter and legacy model-facing names can be normalized.
public struct AgentMCPToolSet: Sendable {
    private let owners: [String: String]
    private let suffixes: [String]
    private let reserved: Set<String>

    public init(names: [String], pluginKeys: [String] = []) {
        reserved = Set(pluginKeys + AgentCapability.allCases.map(\.id))
        var aliases: [String: String] = [:]
        for name in names { aliases[name] = name }
        for name in names {
            let alias = Self.normalized(name)
            if aliases[alias] == nil { aliases[alias] = name }
        }
        owners = aliases
        suffixes = aliases.keys.sorted { $0.count > $1.count }
    }

    private static func normalized(_ name: String) -> String {
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789_.-")
        if name.unicodeScalars.allSatisfy({ allowed.contains($0) }) { return name }
        let mapped = name.utf16.map { unit -> String in
            guard let scalar = UnicodeScalar(unit), allowed.contains(scalar) else { return "_" }
            return String(scalar)
        }.joined().trimmingCharacters(in: CharacterSet(charactersIn: "_"))
        if !mapped.isEmpty { return mapped }
        let hash = name.utf16.reduce(Int32(0)) { ($0 &* 31) &+ Int32($1) }
        return "server_\(abs(Int(hash)))"
    }

    private func split(_ token: String) -> (server: String, tool: String?)? {
        guard !reserved.contains(token) else { return nil }
        if token.hasPrefix("mcp_"), let exact = owners[String(token.dropFirst(4))] { return (exact, nil) }
        if owners[token] == token { return (token, nil) }
        guard let suffix = suffixes.first(where: { token.hasSuffix("_mcp_" + $0) }),
              let owner = owners[suffix] else { return nil }
        // A server or tool name may itself contain the action delimiter.
        return (owner, String(token.dropLast(5 + suffix.count)))
    }

    public func owner(of token: String) -> String? { split(token)?.server }

    private func toolName(_ key: String, on server: String) -> String? {
        guard let entry = split(key), entry.server == server else { return nil }
        return entry.tool
    }

    public func contains(_ server: String, in selection: AgentToolSelection) -> Bool {
        selection.tools.contains { owner(of: $0) == server }
    }

    public func includes(_ key: String, on server: String, in selection: AgentToolSelection) -> Bool {
        guard let name = toolName(key, on: server) else { return false }
        return selection.tools.contains {
            let item = toolName($0, on: server)
            return item == name || item == "sys__all__sys"
        }
    }

    /// Expanding a wildcard into explicit tools makes a single exclusion
    /// effective. The server marker keeps an empty selection attached.
    public func setTool(_ key: String, on server: String, tools: [String], enabled: Bool, in selection: inout AgentToolSelection) {
        guard let name = toolName(key, on: server), tools.contains(key) else { return }
        selection.add("sys__server__sys_mcp_" + server)
        let wildcards = selection.tools.filter { toolName($0, on: server) == "sys__all__sys" }
        if !wildcards.isEmpty {
            for wildcard in wildcards { selection.remove(wildcard) }
            for tool in tools where owner(of: tool) == server { selection.add(tool) }
        }
        if enabled {
            selection.add(key)
        } else {
            for token in selection.tools where toolName(token, on: server) == name { selection.remove(token) }
        }
    }

    public func set(_ server: String, tools: [String], enabled: Bool, in selection: inout AgentToolSelection) {
        guard owners[server] == server else { return }
        if enabled {
            selection.add("sys__server__sys_mcp_" + server)
            if tools.isEmpty {
                selection.add("sys__all__sys_mcp_" + server)
            } else {
                for key in tools where owner(of: key) == server { selection.add(key) }
            }
        } else {
            for key in selection.tools where owner(of: key) == server { selection.remove(key) }
        }
    }
}
