import Foundation
import LibreChatDomain

/// The ACL-backed resource types the sharing editor covers.
public enum ShareableResourceType: String, Sendable {
    case eventConnection
    case agent
    case promptGroup
    case mcpServer
    case skill
    /// Access to an agent through the Agents API ("Remote access").
    case remoteAgent

    /// The role permission family whose `SHARE*` bits scope sharing.
    var permissionType: String {
        switch self {
        case .eventConnection: "AGENT_EVENTS"
        case .agent: "AGENTS"
        case .promptGroup: "PROMPTS"
        case .mcpServer: "MCP_SERVERS"
        case .skill: "SKILLS"
        case .remoteAgent: "REMOTE_AGENTS"
        }
    }

    public var viewerRoleID: String { "\(rawValue)_viewer" }
    public var ownerRoleID: String { "\(rawValue)_owner" }
}

/// A user, group or role holding a grant. The server's object is kept whole so
/// a save sends back exactly what it listed, with only the role changed.
public struct SharePrincipal: Codable, Equatable, Identifiable, Sendable {
    public var fields: [String: JSONValue]

    public init(fields: [String: JSONValue]) {
        self.fields = fields
    }

    public init(from decoder: Decoder) throws {
        fields = try decoder.singleValueContainer().decode([String: JSONValue].self)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(fields)
    }

    public var type: String { fields["type"]?.stringValue ?? "" }
    public var name: String { fields["name"]?.stringValue ?? fields["email"]?.stringValue ?? "Unknown" }
    public var email: String? { fields["email"]?.stringValue }
    public var accessRoleID: String? {
        get { fields["accessRoleId"]?.stringValue }
        set { fields["accessRoleId"] = newValue.map(JSONValue.string) ?? .null }
    }

    /// The web's `principalKey`: the local id when present, else the source id,
    /// so a listed grant and a search result for the same person match.
    public var id: String {
        let key = fields["id"]?.stringValue ?? fields["idOnTheSource"]?.stringValue ?? ""
        return "\(type)-\(key)"
    }
}

public struct ResourceShareState: Equatable, Sendable {
    public var principals: [SharePrincipal]
    public var isPublic: Bool
    public var publicRoleID: String?

    public init(principals: [SharePrincipal], isPublic: Bool, publicRoleID: String?) {
        self.principals = principals
        self.isPublic = isPublic
        self.publicRoleID = publicRoleID
    }
}

public struct ShareAccessRole: Decodable, Equatable, Identifiable, Sendable {
    public var accessRoleId: String
    public var name: String?
    public var description: String?

    public var id: String { accessRoleId }

    public var label: String {
        switch name {
        case "com_ui_role_viewer": "Viewer"
        case "com_ui_role_editor": "Editor"
        case "com_ui_role_owner": "Owner"
        case let name? where !name.isEmpty && !name.hasPrefix("com_"): name
        default: accessRoleId
        }
    }
}

/// Who this account may share with, from its role: `SHARE` for people,
/// `SHARE_GROUPS` (inheriting `SHARE`) for groups and roles, `SHARE_PUBLIC` for
/// everyone, each person or group lookup also needing its people-picker bit.
public struct ShareScopes: Equatable, Sendable {
    public var principalTypes: [String]
    public var everyone: Bool

    public var canShare: Bool { !principalTypes.isEmpty || everyone }

    public init(principalTypes: [String], everyone: Bool) {
        self.principalTypes = principalTypes
        self.everyone = everyone
    }

    public init(role: JSONValue, resourceType: ShareableResourceType, eventManager: Bool = false) {
        func flags(_ type: String) -> [String: JSONValue] {
            guard case let .object(root) = role,
                  case let .object(permissions)? = root["permissions"],
                  case let .object(family)? = permissions[type] else { return [:] }
            return family
        }
        let family = flags(resourceType.permissionType)
        let picker = flags("PEOPLE_PICKER")
        let event = resourceType == .eventConnection
        let people = event || family["SHARE"]?.boolValue == true
        let groups = event || (family["SHARE_GROUPS"]?.boolValue ?? people) == true
        var types: [String] = []
        if people, picker["VIEW_USERS"]?.boolValue == true { types.append("user") }
        if groups, picker["VIEW_GROUPS"]?.boolValue == true { types.append("group") }
        if groups, picker["VIEW_ROLES"]?.boolValue == true { types.append("role") }
        self.init(principalTypes: types, everyone: event ? eventManager : family["SHARE_PUBLIC"]?.boolValue == true)
    }
}

struct ResourcePermissionsDTO: Decodable, Sendable {
    var principals: [SharePrincipal]?
    var `public`: Bool?
    var publicAccessRoleId: String?
}

struct PrincipalSearchDTO: Decodable, Sendable {
    var results: [SharePrincipal]?
}

struct ResourcePermissionsUpdateDTO: Encodable, Sendable {
    var updated: [SharePrincipal]
    var removed: [SharePrincipal]
    var `public`: Bool?
    var publicAccessRoleId: String?
}

public enum LibreChatSharingAPI {
    public static func state(_ type: ShareableResourceType, id: String) -> APIRequest<ResourceShareStateResponse> {
        APIRequest(
            path: "api/permissions/\(type.rawValue)/\(id)",
            pathComponents: ["api", "permissions", type.rawValue, id]
        )
    }

    /// `{ permissionBits }` (VIEW 1, EDIT 2, DELETE 4, SHARE 8).
    public static func effectivePermissions(
        _ type: ShareableResourceType,
        id: String
    ) -> APIRequest<LibreChatAgentEffectivePermissionsDTO> {
        APIRequest(
            path: "api/permissions/\(type.rawValue)/\(id)/effective",
            pathComponents: ["api", "permissions", type.rawValue, id, "effective"]
        )
    }

    public static func roles(_ type: ShareableResourceType) -> APIRequest<[ShareAccessRole]> {
        APIRequest(
            path: "api/permissions/\(type.rawValue)/roles",
            pathComponents: ["api", "permissions", type.rawValue, "roles"]
        )
    }

    public static func search(_ query: String, types: [String]) -> APIRequest<ShareSearchResponse> {
        var items = [URLQueryItem(name: "q", value: query), URLQueryItem(name: "limit", value: "20")]
        items += types.map { URLQueryItem(name: "types", value: $0) }
        return APIRequest(
            path: "api/permissions/search-principals",
            pathComponents: ["api", "permissions", "search-principals"],
            queryItems: items
        )
    }

    /// The web's `computeShareChanges` plus its public-access rule: only what
    /// differs from the loaded state is sent, and the public fields only when
    /// they changed.
    public static func update(
        _ type: ShareableResourceType,
        id: String,
        from current: ResourceShareState,
        to draft: ResourceShareState
    ) throws -> APIRequest<EmptyResponse> {
        let original = Dictionary(current.principals.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var seen = Set<String>()
        let working = draft.principals.filter { seen.insert($0.id).inserted }
        let updated = working.compactMap { share -> SharePrincipal? in
            guard let before = original[share.id] else { return share }
            guard before.accessRoleID != share.accessRoleID else { return nil }
            var roleUpdate = share
            roleUpdate.fields["viewInsights"] = nil
            return roleUpdate
        }
        let removed = current.principals.filter { !seen.contains($0.id) }
        let publicChanged = draft.isPublic != current.isPublic
            || (draft.isPublic && draft.publicRoleID != current.publicRoleID)
        return try APIRequest(
            method: .put,
            path: "api/permissions/\(type.rawValue)/\(id)",
            pathComponents: ["api", "permissions", type.rawValue, id],
            body: ResourcePermissionsUpdateDTO(
                updated: updated,
                removed: removed,
                public: publicChanged ? draft.isPublic : nil,
                publicAccessRoleId: publicChanged && draft.isPublic ? draft.publicRoleID : nil
            )
        )
    }
}

public struct ResourceShareStateResponse: Decodable, Sendable {
    var dto: ResourcePermissionsDTO

    public init(from decoder: Decoder) throws {
        dto = try ResourcePermissionsDTO(from: decoder)
    }

    public var state: ResourceShareState {
        ResourceShareState(
            principals: dto.principals ?? [],
            isPublic: dto.public == true,
            publicRoleID: dto.publicAccessRoleId
        )
    }
}

public struct ShareSearchResponse: Decodable, Sendable {
    var dto: PrincipalSearchDTO

    public init(from decoder: Decoder) throws {
        dto = try PrincipalSearchDTO(from: decoder)
    }

    public var results: [SharePrincipal] { dto.results ?? [] }
}
