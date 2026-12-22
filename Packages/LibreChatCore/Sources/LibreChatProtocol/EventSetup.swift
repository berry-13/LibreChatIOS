import Foundation

public enum EventSetup {
    public struct Access: Decodable, Sendable {
        public let read, manage: Bool
        public let use: Bool?
        public var canList: Bool { read || manage || use == true }
    }

    public struct Source: Decodable, Identifiable, Sendable {
        public let id, name, url, status: String
        public let rotating: Bool
        public let access: Connection.Grant?
    }

    public struct Sources: Decodable, Sendable {
        public let sources: [Source]
        public let configured: Bool
        public let limit: Int?
        public var room: Bool { configured && sources.count < (limit ?? Int.max) }
    }

    public struct Connection: Decodable, Identifiable, Sendable {
        public struct Account: Decodable, Sendable { public let name: String }
        public struct Grant: Decodable, Sendable {
            public struct Owner: Decodable, Sendable { public let name: String? }
            public let permissions: Int
            public let resourceId: String?
            public let owner: Owner?
            public func sharingID(manager: Bool) -> String? {
                guard manager || permissions & 8 != 0, let resourceId, !resourceId.isEmpty else { return nil }
                return resourceId
            }
        }
        public let id, provider, status: String
        public let account: Account
        public let name, kind: String?
        public let operatorSuspended: Bool?
        public let access: Grant?
        public var held: Bool { operatorSuspended ?? (status == "suspended") }
        public var token: Bool { kind == "github_token" }
        public var canDisconnect: Bool { token && ((access?.permissions ?? 0) & 4) != 0 }
    }

    public struct Connections: Decodable, Sendable {
        public let connections: [Connection]
        public let tokens: Bool?
    }

    public struct Usage: Decodable, Sendable {
        public let subscriptions, watches: Int
    }

    public struct Issued: Decodable, Sendable, Identifiable {
        public let source: Source
        public let secret: String
        public var id: String { source.id }
    }

    public struct Removal: Decodable, Sendable {
        public let id: String
        public let removed: Bool
    }

    private static let base = ["api", "agents", "events", "setup"]
    private static func route(_ parts: String...) throws -> [String] {
        guard parts.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." && !$0.contains("/") }) else {
            throw LibreChatProtocolError.invalidResponse
        }
        return base + parts
    }

    public static let access = APIRequest<Access>(path: "api/agents/events/setup/access")
    public static let sources = APIRequest<Sources>(path: "api/agents/events/setup/sources")
    public static let connections = APIRequest<Connections>(path: "api/agents/events/setup/connections")

    public static func usage(_ id: String) throws -> APIRequest<Usage> {
        let path = try route("connections", id, "usage")
        return APIRequest(path: path.joined(separator: "/"), pathComponents: path)
    }

    public static func create(_ name: String) throws -> APIRequest<Issued> {
        let value = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...64).contains(value.utf16.count) else { throw LibreChatProtocolError.invalidResponse }
        return try APIRequest(path: sources.path, body: ["name": value])
    }

    public static func connect(_ token: String) throws -> APIRequest<Connection> {
        let value = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...512).contains(value.utf16.count) else { throw LibreChatProtocolError.invalidResponse }
        return try APIRequest(path: "api/agents/events/setup/tokens", body: ["token": value])
    }

    public static func rotate(_ id: String) throws -> APIRequest<Issued> {
        let path = try route("sources", id, "rotate")
        return APIRequest(method: .post, path: path.joined(separator: "/"), pathComponents: path, retryPolicy: .never)
    }

    public static func retire(_ id: String) throws -> APIRequest<Source> {
        let path = try route("sources", id, "retire")
        return APIRequest(method: .post, path: path.joined(separator: "/"), pathComponents: path, retryPolicy: .never)
    }

    public static func mark(_ id: String, suspended: Bool) throws -> APIRequest<Connection> {
        let path = try route("connections", id)
        return try APIRequest(method: .patch, path: path.joined(separator: "/"), pathComponents: path,
                              body: ["status": suspended ? "suspended" : "active"])
    }

    public enum Resource: String, Sendable { case connections, sources, tokens }

    public static func remove(_ resource: Resource, id: String) throws -> APIRequest<Removal> {
        let path = try route(resource.rawValue, id)
        return APIRequest(method: .delete, path: path.joined(separator: "/"), pathComponents: path, retryPolicy: .never)
    }
}
