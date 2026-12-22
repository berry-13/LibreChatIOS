import Foundation

public enum ChatProvider: String, CaseIterable, Identifiable, Sendable {
    case discord, slack
    public var id: String { rawValue }
    public var name: String { self == .discord ? "Discord" : "Slack" }

    public func ticket(_ input: String, server: URL) -> String? {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.utf8.count <= 4096,
              let url = URLComponents(string: text), let fragment = url.percentEncodedFragment,
              let base = URLComponents(url: server.appending(path: "channels/link"), resolvingAgainstBaseURL: false),
              url.scheme?.lowercased() == base.scheme?.lowercased(),
              url.host?.lowercased() == base.host?.lowercased(), url.port == base.port,
              url.percentEncodedPath == base.percentEncodedPath, url.user == nil, url.password == nil, url.query == nil
        else { return nil }
        let prefix = self == .discord ? "discord." : ""
        let value = fragment.dropFirst(prefix.count)
        guard fragment.hasPrefix(prefix), value.utf8.count == 43,
              value.utf8.allSatisfy({ (65...90).contains($0) || (97...122).contains($0) ||
                  (48...57).contains($0) || $0 == 45 || $0 == 95 }) else { return nil }
        return fragment
    }
}

public struct ChannelConsent: Decodable, Sendable {
    public struct Preview: Decodable, Sendable {
        public let provider, authMode, nextStep, pin: String?
        public let state, revision: String
        public let expiresAtMs: Double
        public let accountLabel, actorHandle, actorName, workspaceName, channelName, scopeType: String?
        public let hasPendingPrompt, emailMatches: Bool?
        public var expires: Date { Date(timeIntervalSince1970: expiresAtMs / 1000) }
        public func canAccept(_ service: ChatProvider, now: Date = Date()) -> Bool {
            guard !revision.isEmpty, state == "pending", now < expires else { return false }
            switch service {
            case .slack: return provider == nil && authMode == nil
            case .discord: return provider == "discord" && authMode == "modal_pin"
            }
        }
    }

    public let ok: Bool
    public let value: Preview?
}

public struct PersonalLinks: Decodable, Sendable {
    public struct Item: Decodable, Identifiable, Sendable {
        public let linkId, revision, state, scopeType: String
        public let actorHandle, channelName, workspaceName, reason, agentId: String?
        public let expiresAtMs: Double
        public var id: String { linkId }
    }
    public let items: [Item]
    public let provider: String
    public let nextCursor: String?
}

public enum ChannelAPI {
    public static func request<T>(_ path: [String], method: HTTPMethod = .get,
                                  query: [String: String] = [:], fields: [String: JSONValue] = [:]) throws -> APIRequest<T> {
        guard path.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." && !$0.contains("/") }) else {
            throw LibreChatProtocolError.invalidResponse
        }
        let parts = ["api"] + path
        let route = parts.joined(separator: "/")
        if method == .get {
            return APIRequest(path: route, pathComponents: parts,
                              queryItems: query.map { URLQueryItem(name: $0.key, value: $0.value) })
        }
        return try APIRequest(method: method, path: route, pathComponents: parts,
                              body: fields, retryPolicy: .never)
    }
}

public enum ChannelRules {
    public static func snowflake(_ value: String) -> Bool {
        value.first != "0" && value.utf8.allSatisfy { (48...57).contains($0) } && UInt64(value) != nil
    }

    public static func validApp(_ service: ChatProvider, id: String, client: String) -> Bool {
        if service == .discord { return snowflake(id) }
        return id.utf8.count <= 256 && id.wholeMatch(of: /A[A-Z0-9]+/) != nil &&
            client.utf8.count <= 512 && client.wholeMatch(of: /[0-9]+\.[0-9]+/) != nil
    }
}
