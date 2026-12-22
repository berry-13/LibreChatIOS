import Foundation

public struct AgentEventActivity: Decodable, Identifiable, Sendable {
    public struct Run: Decodable, Sendable {
        public let status: String
        public let reason: String?
        public let conversationId: String?
    }

    public let id: String
    public let type: String
    public let label: String?
    public let actor: String?
    public let receivedAt: String
    public let outcome: String
    public let reason: String?
    public let run: Run?
}

public struct AgentEventPage: Decodable, Sendable {
    public let activity: [AgentEventActivity]
    public let next: String?
}

public struct AgentSubscriptions: Decodable, Sendable {
    public struct Item: Decodable, Identifiable, Sendable {
        public struct Suspension: Decodable, Sendable {
            public let reason: String
        }

        public let id: String
        public let agentId: String
        public let events: [String]
        public let connection, actors: String?
        public let filters: [String: [String]]?
        public let watch, bots: Bool?
        public let when: EventConditions?
        public let prompt: String
        public let revision: Int?
        public let enabled: Bool
        public let suspended: Suspension?
    }

    public let subscriptions: [Item]
    public let rules: Int?
    public let actors: [String]?
}

public enum AgentEventsAPI {
    public static func available(config: StartupConfigDTO, role: LibreChatRoleDTO) -> Bool {
        config.agentEventsEnabled == true && config.automationsUnavailable != "clustered"
            && role.permissions?.agentEvents?.use == true
    }

    public static func activity(before: String?) -> APIRequest<AgentEventPage> {
        APIRequest(path: "api/agents/events/activity", queryItems: before.map {
            [URLQueryItem(name: "before", value: $0)]
        } ?? [])
    }

    public static func subscriptions() -> APIRequest<AgentSubscriptions> {
        APIRequest(path: "api/agents/events/subscriptions")
    }
}
