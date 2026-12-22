import Foundation
import LibreChatDomain

public struct ScheduleGrant: Decodable, Sendable {
    public struct Tools: Decodable, Sendable {
        public let offered: [String]
        public let allowed: [String]
    }

    public struct Offer: Decodable, Sendable {
        public let digest: String
        public let workspaceDigest: String?
        public let maxLifetimeHours: Int
        public let everything: Bool?
    }

    public let state: String
    public let revision: String?
    public let expiresAtMs: Double?
    public let offer: Offer?
    public let tools: Tools
    public let targets: [KeyMCPGrant.Target]
    public let allowed: [String: [String]]
    public let changed: [String: [String]]
    public let asking: [String: [String]]
    public let approval: Bool
    public let everything: Bool
    public let codeWorkspaces: [CodeWorkspaceSelection]?
}

public struct ScheduleAuthorization: Equatable, Sendable {
    let agent: String
    let originalID: String?
    let workspaces: [CodeWorkspaceSelection]?
    let payload: [String: JSONValue]

    public static func approvals(_ current: Set<String>, allowed: Set<String>,
                                 tool: String, enabled: Bool) -> Set<String> {
        let all = KeyGrantDraft.allTools
        guard allowed.contains(tool) else { return current.intersection(allowed) }
        if tool == all { return enabled ? allowed : [] }
        var result = current.contains(all) ? allowed : current.intersection(allowed)
        if enabled {
            result.insert(tool)
        } else {
            result.remove(all)
            result.remove(tool)
        }
        return result
    }

    static func roots(_ value: [CodeWorkspaceSelection]?) throws -> JSONValue {
        try JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(value))
    }

    public init(grant: ScheduleGrant, original: ScheduleDTO?, draft: ScheduleDraft,
                hours: Int, tools: Set<String>, allow: [String: Set<String>],
                ask: [String: Set<String>], everything: Bool) throws {
        agent = draft.agent
        originalID = original?.id
        workspaces = draft.workspaces
        payload = try Self.fields(grant: grant, hours: hours, tools: tools, allow: allow, ask: ask,
                                  everything: everything, workspace: draft.workspaces != nil,
                                  checkRevision: original?.agent_id == draft.agent)
    }

    public static func fields(grant: ScheduleGrant, hours: Int, tools: Set<String>,
                              allow: [String: Set<String>], ask: [String: Set<String>],
                              everything: Bool, workspace: Bool = false,
                              checkRevision: Bool = true) throws -> [String: JSONValue] {
        guard let offer = grant.offer, !offer.digest.isEmpty, hours >= 1,
              hours <= min(8760, offer.maxLifetimeHours), tools.isSubset(of: grant.tools.offered),
              !everything || offer.everything == true,
              everything || !tools.isEmpty || allow.values.contains(where: { !$0.isEmpty }),
              (!workspace && grant.codeWorkspaces == nil) || everything || tools.contains("execute_code")
        else { throw LibreChatProtocolError.invalidResponse }
        for (server, selected) in allow.merging(ask, uniquingKeysWith: { $0.union($1) }) where !selected.isEmpty {
            guard let target = grant.targets.first(where: { $0.id == server }),
                  selected.isSubset(of: target.tools) else { throw LibreChatProtocolError.invalidResponse }
        }
        for (server, requested) in ask where !requested.isEmpty {
            guard grant.approval, everything || requested.isSubset(of: allow[server] ?? []) else {
                throw LibreChatProtocolError.invalidResponse
            }
        }
        func map(_ choices: [String: Set<String>]) -> JSONValue {
            .object(choices.filter { !$0.value.isEmpty }.mapValues { .array($0.sorted().map(JSONValue.string)) })
        }
        var body: [String: JSONValue] = [
            "offerDigest": .string(offer.digest), "lifetimeHours": .number(Double(hours)),
            "allow": everything ? .object([:]) : map(allow), "ask": map(ask)
        ]
        if let digest = offer.workspaceDigest { body["workspaceDigest"] = .string(digest) }
        if checkRevision {
            body["expectedRevision"] = grant.revision.map(JSONValue.string) ?? .null
        }
        if everything { body["everything"] = .bool(true) }
        else { body["tools"] = .array(tools.sorted().map(JSONValue.string)) }
        return body
    }

    public static func offer(original: ScheduleDTO?, draft: ScheduleDraft) throws -> APIRequest<ScheduleGrant> {
        var fields: [String: JSONValue] = ["agent_id": .string(draft.agent)]
        if let original, original.agent_id == draft.agent { fields["scheduleId"] = .string(original.id) }
        if draft.workspaces != original?.codeWorkspaces { fields["codeWorkspaces"] = try roots(draft.workspaces) }
        return try APIRequest(path: "api/schedules/mcp-consent/offer", body: fields)
    }

    public static func status(_ id: String) -> APIRequest<ScheduleGrant> {
        APIRequest(path: "api/schedules/\(id)/mcp-consent", pathComponents: ["api", "schedules", id, "mcp-consent"])
    }

    public func confirm() throws -> APIRequest<ScheduleGrant> {
        guard let id = originalID, payload["expectedRevision"] != nil else { throw LibreChatProtocolError.invalidResponse }
        return try APIRequest(path: "api/schedules/\(id)/mcp-consent",
                              pathComponents: ["api", "schedules", id, "mcp-consent"], body: payload)
    }

    public static func revoke(_ id: String, revision: String) throws -> APIRequest<EmptyResponse> {
        try APIRequest(method: .delete, path: "api/schedules/\(id)/mcp-consent",
                       pathComponents: ["api", "schedules", id, "mcp-consent"],
                       body: ["expectedRevision": revision])
    }
}
