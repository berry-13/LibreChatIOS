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

/// The tool list of an agent being edited. Entries this editor does not
/// manage (capabilities, MCP tools, actions) are carried through untouched.
public struct AgentToolSelection: Equatable, Sendable {
    public private(set) var tools: [String]

    public init(tools: [String]) {
        var seen = Set<String>()
        self.tools = tools.filter { seen.insert($0).inserted }
    }

    public func contains(_ key: String) -> Bool { tools.contains(key) }

    public mutating func add(_ key: String) {
        if !tools.contains(key) { tools.append(key) }
    }

    public mutating func remove(_ key: String) {
        tools.removeAll { $0 == key }
    }
}
