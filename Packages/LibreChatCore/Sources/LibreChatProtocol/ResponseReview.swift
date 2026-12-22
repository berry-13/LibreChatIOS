import Foundation
import LibreChatDomain

public struct ResponseReview: Decodable, Equatable, Sendable {
    public struct Intent: Decodable, Equatable, Sendable {
        public let intentId: String
        public let decision: JSONValue
    }

    private struct Authorization: Decodable, Equatable, Sendable {
        let expiresAt: Double
    }

    public let responseId: String
    public let status: String
    public let recovery: String?
    public let pendingAction: JSONValue?
    public let pendingDecision: Intent?
    public let canSubmitDecision: Bool?
    private let oauth: [Authorization]

    public var running: Bool { status == "queued" || status == "in_progress" }
    public var actionID: String? { pendingAction?["actionId"]?.stringValue }
    public var needsSignIn: Bool {
        oauth.contains { $0.expiresAt > Date().timeIntervalSince1970 * 1000 }
    }

    public func interaction(now: Date = Date()) -> PendingInteraction? {
        guard running, recovery == nil, canSubmitDecision == true,
              let actionID, (1...256).contains(actionID.utf16.count),
              let expiry = pendingAction?["expiresAt"]?.doubleValue,
              expiry > now.timeIntervalSince1970 * 1000 else { return nil }
        return LibreChatGenerationDecoder().pendingInteraction(from: pendingAction)
    }

    public static func identifier(_ input: String, server: URL) -> String? {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        func valid(_ value: String) -> Bool {
            (1...256).contains(value.utf8.count) && value.utf8.allSatisfy {
                (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45 || $0 == 95
            }
        }
        if valid(text) { return text }
        guard let link = URLComponents(string: text), let base = URLComponents(url: server, resolvingAgainstBaseURL: false),
              link.scheme?.lowercased() == base.scheme?.lowercased(), link.host?.lowercased() == base.host?.lowercased(),
              link.port == base.port, link.user == nil, link.password == nil, link.query == nil, link.fragment == nil else {
            return nil
        }
        let prefix = base.percentEncodedPath.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let path = (prefix.isEmpty ? "" : "/" + prefix) + "/responses/"
        guard link.percentEncodedPath.hasPrefix(path), link.percentEncodedPath.hasSuffix("/review") else { return nil }
        let id = String(link.percentEncodedPath.dropFirst(path.count).dropLast("/review".count))
        return valid(id) ? id : nil
    }

    private static func route(_ id: String, _ operation: String = "review") -> [String] {
        ["api", "agents", "responses", id, operation]
    }

    public static func read(_ id: String) -> APIRequest<Self> {
        let path = route(id)
        return APIRequest(path: path.joined(separator: "/"), pathComponents: path)
    }

    public func decision(_ value: JSONValue, now: Date = Date()) throws -> APIRequest<JSONValue> {
        guard interaction(now: now) != nil, value["actionId"]?.stringValue == actionID,
              pendingDecision == nil || pendingDecision?.decision == value else {
            throw LibreChatProtocolError.invalidResponse
        }
        let path = Self.route(responseId)
        return try APIRequest(path: path.joined(separator: "/"), pathComponents: path, body: value, retryPolicy: .never)
    }

    public func cancel() throws -> APIRequest<JSONValue> {
        guard running else { throw LibreChatProtocolError.invalidResponse }
        let path = Self.route(responseId, "cancel")
        return try APIRequest(path: path.joined(separator: "/"), pathComponents: path,
                              body: JSONValue.object([:]), retryPolicy: .never)
    }

    public func accepts(_ receipt: JSONValue, cancel: Bool) -> Bool {
        guard let state = receipt["status"]?.stringValue else { return false }
        if cancel {
            return receipt["id"]?.stringValue == responseId
                && ["queued", "in_progress", "completed", "failed", "incomplete", "cancelled"].contains(state)
        }
        guard let actionID, let intent = receipt["intentId"]?.stringValue, !intent.isEmpty else { return false }
        return receipt["responseId"]?.stringValue == responseId && receipt["actionId"]?.stringValue == actionID
            && (pendingDecision == nil || pendingDecision?.intentId == intent)
            && ["queued", "settled"].contains(state)
    }
}
