import Foundation

/// One feature's role permissions, as the web's per-feature Admin Settings
/// dialogs edit them (`AdminSettingsDialog` and its callers).
public enum RolePermissionSection: String, CaseIterable, Identifiable, Hashable, Sendable {
    case prompts, agents, memories, mcpServers, skills, marketplace, remoteAgents

    public var id: String { rawValue }

    /// The role's `permissions` key.
    public var permissionType: String {
        switch self {
        case .prompts: "PROMPTS"
        case .agents: "AGENTS"
        case .memories: "MEMORIES"
        case .mcpServers: "MCP_SERVERS"
        case .skills: "SKILLS"
        case .marketplace: "MARKETPLACE"
        case .remoteAgents: "REMOTE_AGENTS"
        }
    }

    /// `PUT /api/roles/:name/<path>`.
    public var path: String {
        switch self {
        case .prompts: "prompts"
        case .agents: "agents"
        case .memories: "memories"
        case .mcpServers: "mcp-servers"
        case .skills: "skills"
        case .marketplace: "marketplace"
        case .remoteAgents: "remote-agents"
        }
    }

    public var title: String {
        switch self {
        case .prompts: "Prompts"
        case .agents: "Agents"
        case .memories: "Memories"
        case .mcpServers: "MCP Servers"
        case .skills: "Skills"
        case .marketplace: "Marketplace"
        case .remoteAgents: "API Agents"
        }
    }

    /// The switches the web shows, in its order and words.
    public var toggles: [(permission: String, label: String)] {
        switch self {
        case .prompts: [("USE", "Allow using Prompts"), ("CREATE", "Allow creating Prompts")]
        case .agents: [("USE", "Allow using Agents"), ("CREATE", "Allow creating Agents")]
        case .memories: [
            ("USE", "Allow using Memories"),
            ("CREATE", "Allow creating Memories"),
            ("UPDATE", "Allow updating Memories"),
            ("READ", "Allow reading Memories"),
            ("OPT_OUT", "Allow users to opt out of Memories"),
        ]
        case .mcpServers: [
            ("USE", "Allow users to use MCP servers"),
            ("CREATE", "Allow users to create MCP servers"),
            ("CONFIGURE_OBO", "Allow users to configure On-Behalf-Of (OBO) on MCP servers"),
        ]
        case .skills: [("USE", "Allow using Skills"), ("CREATE", "Allow creating Skills")]
        case .marketplace: [("USE", "Allow using Marketplace")]
        case .remoteAgents: [
            ("USE", "Allow users to create API keys and query agents remotely"),
            ("CREATE", "Allow users to create agents via API"),
        ]
        }
    }

    /// The sharing master switch's label, for the types that carry share scopes.
    public var sharingLabel: String? {
        switch self {
        case .prompts: "Allow users to share prompts"
        case .agents: "Allow users to share agents"
        case .mcpServers: "Allow users to share MCP servers"
        case .skills: "Allow users to share skills"
        case .remoteAgents: "Allow users to grant API access to agents to others"
        case .memories, .marketplace: nil
        }
    }
}

/// Who a resource may be shared with, each needing a directory lookup on
/// the people picker (`sharing.ts`).
public enum ShareScope: String, CaseIterable, Hashable, Sendable {
    case people, groups, everyone

    public var permission: String {
        switch self {
        case .people: "SHARE"
        case .groups: "SHARE_GROUPS"
        case .everyone: "SHARE_PUBLIC"
        }
    }

    public var lookups: [String] {
        switch self {
        case .people: ["VIEW_USERS"]
        case .groups: ["VIEW_GROUPS", "VIEW_ROLES"]
        case .everyone: []
        }
    }

    public var label: String {
        switch self {
        case .people: "...with specific people"
        case .groups: "...with groups & roles"
        case .everyone: "...with everyone in the org"
        }
    }

    public var badge: String? {
        switch self {
        case .people: "auto-enables viewing users"
        case .groups: "auto-enables viewing groups / roles"
        case .everyone: nil
        }
    }

    public var warning: String? {
        switch self {
        case .people: "This won't work until viewing users is on. Saving turns it on."
        case .groups: "This won't work until viewing groups and roles is on. Saving turns it on."
        case .everyone: nil
        }
    }

    public var subtitle: String? {
        self == .everyone ? "public share, the old \"share publicly\"" : nil
    }

    /// The web's `getShareScopes`: a role stored before `SHARE_GROUPS`
    /// existed inherits it from `SHARE`.
    public static func scopes(_ flags: [String: Bool]?) -> [ShareScope: Bool] {
        let people = flags?["SHARE"] == true
        return [
            .people: people,
            .groups: (flags?["SHARE_GROUPS"] ?? people) == true,
            .everyone: flags?["SHARE_PUBLIC"] == true,
        ]
    }

    /// The web's `getSharingConflicts` for one type: scopes on while a
    /// lookup they need is off.
    public static func conflicts(_ flags: [String: Bool]?, picker: [String: Bool]?) -> Set<ShareScope> {
        let scopes = scopes(flags)
        return Set(allCases.filter { scope in
            scopes[scope] == true && scope.lookups.contains { picker?[$0] != true }
        })
    }
}

public enum RolePermissionRules {
    public static let systemRoles = ["USER", "ADMIN"]
    public static let adminRole = "ADMIN"
    public static let peoplePickerType = "PEOPLE_PICKER"

    /// The web's `roleDefaults`, for a role that does not carry a type yet:
    /// a custom role falls back to the USER defaults.
    public static func defaults(role: String, type: String) -> [String: Bool] {
        if role == adminRole {
            let bits: [String] = switch type {
            case "MEMORIES": ["USE", "CREATE", "UPDATE", "READ", "OPT_OUT"]
            case "PEOPLE_PICKER": ["VIEW_USERS", "VIEW_GROUPS", "VIEW_ROLES"]
            case "MARKETPLACE": ["USE"]
            case "MCP_SERVERS": ["USE", "CREATE", "SHARE", "SHARE_GROUPS", "SHARE_PUBLIC", "CONFIGURE_OBO"]
            default: ["USE", "CREATE", "SHARE", "SHARE_GROUPS", "SHARE_PUBLIC"]
            }
            return Dictionary(uniqueKeysWithValues: bits.map { ($0, true) })
        }
        switch type {
        case "PROMPTS", "AGENTS", "SKILLS":
            return ["USE": true, "CREATE": true, "SHARE": false, "SHARE_GROUPS": false, "SHARE_PUBLIC": false]
        case "MCP_SERVERS":
            return ["USE": true, "CREATE": false, "SHARE": false, "SHARE_GROUPS": false, "SHARE_PUBLIC": false, "CONFIGURE_OBO": false]
        case "REMOTE_AGENTS":
            return ["USE": false, "CREATE": false, "SHARE": false, "SHARE_GROUPS": false, "SHARE_PUBLIC": false]
        case "PEOPLE_PICKER":
            return ["VIEW_USERS": false, "VIEW_GROUPS": false, "VIEW_ROLES": false]
        case "MARKETPLACE":
            return ["USE": false]
        default:
            return [:]
        }
    }

    /// The form's starting values: the stored flags, with share scopes read
    /// through `ShareScope.scopes` for the types that have them.
    public static func formValues(_ flags: [String: Bool], section: RolePermissionSection) -> [String: Bool] {
        guard section.sharingLabel != nil else { return flags }
        var values = flags
        for (scope, on) in ShareScope.scopes(flags) { values[scope.permission] = on }
        return values
    }

    /// Turning USE off for ADMIN hides the feature for every admin, so the
    /// web asks for the role name typed out first.
    public static func revokesAdminUse(role: String, section: RolePermissionSection, original: [String: Bool], edited: [String: Bool]) -> Bool {
        role == adminRole
            && section.toggles.contains { $0.permission == "USE" }
            && original["USE"] == true
            && edited["USE"] == false
    }

    /// The server refuses a sharing scope whose lookup the same update turns off.
    public static let lookupRequiredMessage = "people picker lookup"
}

/// A role as `GET /api/roles/:name` returns it: unknown or non-boolean flags
/// are skipped.
public struct RolePermissionsSnapshot: Decodable, Hashable, Sendable {
    public var name: String
    public var permissions: [String: [String: Bool]]

    public init(name: String, permissions: [String: [String: Bool]]) {
        self.name = name
        self.permissions = permissions
    }

    private enum CodingKeys: String, CodingKey { case name, permissions }

    private struct AnyKey: CodingKey {
        var stringValue: String
        var intValue: Int? { nil }
        init(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { nil }
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        name = try container.decodeIfPresent(String.self, forKey: .name) ?? ""
        var permissions: [String: [String: Bool]] = [:]
        if let types = try? container.nestedContainer(keyedBy: AnyKey.self, forKey: .permissions) {
            for type in types.allKeys {
                guard let bits = try? types.nestedContainer(keyedBy: AnyKey.self, forKey: type) else { continue }
                var flags: [String: Bool] = [:]
                for bit in bits.allKeys {
                    if let value = try? bits.decode(Bool.self, forKey: bit) { flags[bit.stringValue] = value }
                }
                permissions[type.stringValue] = flags
            }
        }
        self.permissions = permissions
    }

    /// The web's `resolvePermissions`: the stored flags, else the defaults.
    public func flags(for type: String) -> [String: Bool] {
        if let stored = permissions[type] { return stored }
        let base = RolePermissionRules.systemRoles.contains(name) ? name : "USER"
        return RolePermissionRules.defaults(role: base, type: type)
    }
}

public struct RoleList: Decodable, Hashable, Sendable {
    public struct Entry: Decodable, Hashable, Sendable { public var name: String }
    public var roles: [Entry]
}
