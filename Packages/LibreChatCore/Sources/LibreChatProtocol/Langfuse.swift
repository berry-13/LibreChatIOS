import Foundation

public struct LangfuseAccess: Equatable, Sendable {
    public let connection: Bool
    public let prompts: Bool
    public let canSync: Bool

    public init?(_ config: StartupConfigDTO?) {
        connection = config?.langfuseConnectionAccess == true
        prompts = config?.langfusePromptSyncAccess == true
        canSync = prompts && config?.langfusePromptManageAccess == true
        guard connection || prompts else { return nil }
    }
}

public struct LangfuseStatus: Decodable, Sendable {
    public struct Destination: Decodable, Sendable {
        public let key: String
        public let baseUrl: String
    }
    public struct PromptSync: Decodable, Sendable {
        public let available: Bool
        public let enabled: Bool
    }
    public let connectionAvailable: Bool?
    public let configured: Bool
    public let enabled: Bool
    public let destinations: [Destination]
    public let destination: String?
    fileprivate let publicKey: String?
    public let promptSync: PromptSync

    public var initialDestination: String {
        destination ?? destinations.first?.key ?? ""
    }

    public func hasDestination(_ key: String) -> Bool {
        destinations.contains { $0.key == key }
    }
}

public struct LangfuseCredentials: Sendable {
    public var destination: String
    public var publicKey = ""
    public var secretKey = ""

    public init(destination: String = "") {
        self.destination = destination
    }

    public func changed(from status: LangfuseStatus) -> Bool {
        destination != status.initialDestination || !publicKey.isEmpty || !secretKey.isEmpty
    }

    // Blank fields preserve the stored pair only for an unchanged destination.
    // A retired destination can still be disabled with its original identity.
    private func fields(_ status: LangfuseStatus, enabled: Bool?) throws -> [String: JSONValue] {
        let replacement = publicKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let key = replacement.isEmpty && status.destination == destination ? status.publicKey ?? "" : replacement
        let secret = secretKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let unchanged = status.configured && destination == status.destination && key == status.publicKey
        guard status.connectionAvailable != false, !destination.isEmpty, !key.isEmpty,
              unchanged || !secret.isEmpty,
              status.hasDestination(destination) || (enabled == false && unchanged && secret.isEmpty)
        else { throw LibreChatProtocolError.invalidResponse }
        var body: [String: JSONValue] = ["destination": .string(destination), "publicKey": .string(key)]
        if !secret.isEmpty { body["secretKey"] = .string(secret) }
        if let enabled { body["enabled"] = .bool(enabled) }
        return body
    }

    public func test(_ status: LangfuseStatus) throws -> APIRequest<LangfuseTestResult> {
        try APIRequest(path: "api/admin/langfuse/connection/test", body: fields(status, enabled: nil))
    }

    public func save(_ status: LangfuseStatus, enabled: Bool) throws -> APIRequest<LangfuseStatus> {
        try APIRequest(method: .put, path: "api/admin/langfuse/connection", body: fields(status, enabled: enabled))
    }

    public func canTest(_ status: LangfuseStatus) -> Bool {
        (try? fields(status, enabled: nil)) != nil
    }
}

public struct LangfuseTestResult: Decodable, Sendable {
    public let success: Bool
    public let errorCode: String?
}

public struct LangfuseSyncResult: Decodable, Sendable {
    public let created: Int
    public let unchanged: Int
    public let skipped: Int
    public let complete: Bool?
}

public struct LangfusePage: Decodable, Sendable {
    public struct Metadata: Decodable, Sendable {
        public let page: Int
        public let totalPages: Int
    }
    public struct Item: Decodable, Sendable {
        public let name: String
        public let type: String
        public let versions: [Int]
        public let labels: [String]
        public let tags: [String]
    }
    public let items: [Item]
    public let meta: Metadata
}

public struct LangfusePrompt: Decodable, Sendable {
    public let name: String
    public let version: Int
    public let labels: [String]
    public let prompt: String
}

public enum LangfuseAPI {
    public static func status() -> APIRequest<LangfuseStatus> {
        APIRequest(path: "api/admin/langfuse/connection")
    }

    public static func setPromptSync(_ enabled: Bool) throws -> APIRequest<LangfuseStatus> {
        try APIRequest(method: .put, path: "api/admin/langfuse/prompt-sync", body: ["enabled": enabled])
    }

    public static func sync() -> APIRequest<LangfuseSyncResult> {
        APIRequest(method: .post, path: "api/admin/langfuse/prompts/sync", retryPolicy: .never)
    }

    public static func prompts(page: Int, name: String, label: String, tag: String) -> APIRequest<LangfusePage> {
        var query = [URLQueryItem(name: "page", value: String(page)), URLQueryItem(name: "limit", value: "25")]
        for (field, raw) in [("name", name), ("label", label), ("tag", tag)] {
            let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if !value.isEmpty { query.append(URLQueryItem(name: field, value: value)) }
        }
        return APIRequest(path: "api/admin/langfuse/prompts", queryItems: query)
    }

    public static func prompt(_ name: String, version: Int?) -> APIRequest<LangfusePrompt> {
        APIRequest(
            path: "api/admin/langfuse/prompts/\(name)",
            pathComponents: ["api", "admin", "langfuse", "prompts", name],
            queryItems: version.map { [URLQueryItem(name: "version", value: String($0))] } ?? []
        )
    }
}
