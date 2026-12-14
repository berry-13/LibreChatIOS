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
/// manage (MCP tools, actions) are carried through untouched.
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
    public func rebasingActions(onto serverTools: [String]) -> AgentToolSelection {
        var copy = self
        copy.tools = tools.filter { !Self.isActionTool($0) }
        for tool in serverTools where Self.isActionTool(tool) && !copy.tools.contains(tool) {
            copy.tools.append(tool)
        }
        return copy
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
