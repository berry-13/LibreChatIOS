import Foundation
import LibreChatDomain

/// LibreChat's server-owned queued turns (`/api/agents/chat/queued-turns`),
/// as the web's data service calls them.
public enum LibreChatQueuedTurnsAPI {
    static let root = ["api", "agents", "chat", "queued-turns"]
    /// The server's cap on known request IDs in one list read.
    static let maximumKnownIDs = 100

    /// `POST`. A turn that carries a reasoning override needs protocol v3,
    /// and the versioned route is itself the capability gate.
    public static func enqueue(_ request: QueuedTurnRequest) throws -> APIRequest<JSONValue> {
        let components = request.reasoningOverride == nil ? root : root + ["v3"]
        return try APIRequest(
            method: .post,
            path: components.joined(separator: "/"),
            pathComponents: components,
            body: EnqueueBody(request),
            retryPolicy: .never
        )
    }

    /// `GET ?conversationId=&clientRequestIds=`: the conversation's queue,
    /// including settled rows for the request IDs this client still holds.
    public static func list(conversationID: String, clientRequestIDs: [String] = []) -> APIRequest<JSONValue> {
        var seen = Set<String>()
        let known = clientRequestIDs.filter { seen.insert($0).inserted }.prefix(maximumKnownIDs)
        return APIRequest(
            path: root.joined(separator: "/"),
            pathComponents: root,
            queryItems: [URLQueryItem(name: "conversationId", value: conversationID)]
                + known.map { URLQueryItem(name: "clientRequestIds", value: $0) }
        )
    }

    /// `DELETE /:queuedTurnId`.
    public static func cancel(queuedTurnID: String) -> APIRequest<JSONValue> {
        let components = root + [queuedTurnID]
        return APIRequest(
            method: .delete,
            path: components.joined(separator: "/"),
            pathComponents: components,
            retryPolicy: .never
        )
    }

    // MARK: - Responses

    /// The enqueue receipt and the server's capability, or how it failed.
    public static func enqueued(from response: HTTPResponse) throws -> (receipt: QueuedTurnReceipt, capability: QueuedTurnCapability) {
        let object = try success(response)
        guard let receipt = object["receipt"].flatMap(receipt(from:)) else {
            throw QueuedTurnFailure.uncertain
        }
        return (receipt, capability(from: object["capability"]))
    }

    /// The conversation's receipts, the server's capability and the queue revision.
    public static func listed(from response: HTTPResponse) throws -> (
        receipts: [QueuedTurnReceipt], capability: QueuedTurnCapability, revision: Int?
    ) {
        let object = try success(response)
        guard let values = object["queuedTurns"]?.arrayValue else { throw LibreChatProtocolError.invalidResponse }
        return (
            values.compactMap(receipt(from:)),
            capability(from: object["capability"]),
            object["revision"]?.intValue
        )
    }

    public static func cancelled(from response: HTTPResponse) throws -> QueuedTurnReceipt {
        let object = try success(response)
        guard let receipt = object["receipt"].flatMap(receipt(from:)) else { throw LibreChatProtocolError.invalidResponse }
        return receipt
    }

    /// The web's `isDefiniteQueuedTurnsUnsupported` and
    /// `isDefiniteQueuedTurnRejection`: a missing route or an explicit
    /// unsupported code keeps the follow-up local; another origin 4xx proves
    /// nothing was committed, except timeouts and early data, which an
    /// intermediary can send while the origin request continues.
    public static func failure(status: Int, code: String?, message: String? = nil) -> QueuedTurnFailure {
        let unsupportedCodes: Set<String> = ["QUEUED_TURNS_UNSUPPORTED", "QUEUED_TURN_PRIORITY_UNSUPPORTED"]
        if (status == 404 && code == nil) || (status == 501 && (code == nil || unsupportedCodes.contains(code ?? ""))) {
            return .unsupported
        }
        if (400..<500).contains(status), status != 408, status != 425 {
            return .rejected(code: code, message: message)
        }
        return .uncertain
    }

    private static func success(_ response: HTTPResponse) throws -> [String: JSONValue] {
        let body = try? JSONDecoder().decode(JSONValue.self, from: response.data)
        guard (200..<300).contains(response.statusCode) else {
            if response.statusCode == 401 { throw LibreChatProtocolError.unauthorized }
            let object = body?.objectValue
            throw failure(
                status: response.statusCode,
                code: object?["code"]?.stringValue,
                message: object?["message"]?.stringValue ?? object?["error"]?.stringValue
            )
        }
        guard let object = body?.objectValue else { throw LibreChatProtocolError.invalidResponse }
        return object
    }

    static func capability(from value: JSONValue?) -> QueuedTurnCapability {
        guard let object = value?.objectValue, object["supported"] == .bool(true) else { return .unsupported }
        return .supported(
            durable: object["durability"]?.stringValue == "durable",
            protocolVersion: object["protocolVersion"]?.intValue
        )
    }

    /// A receipt with every field the schema requires, else nil.
    static func receipt(from value: JSONValue) -> QueuedTurnReceipt? {
        guard let object = value.objectValue,
              let id = nonEmpty(object["queuedTurnId"]),
              let clientRequestID = nonEmpty(object["clientRequestId"]),
              let conversationID = nonEmpty(object["conversationId"]),
              let parentMessageID = nonEmpty(object["parentMessageId"]),
              let text = object["text"]?.stringValue,
              let status = object["status"]?.stringValue.flatMap(QueuedTurnStatus.init(rawValue:)),
              let revision = object["revision"]?.intValue, revision >= 0,
              let createdAt = object["createdAt"]?.stringValue,
              let updatedAt = object["updatedAt"]?.stringValue else { return nil }
        let failure = object["failure"]?.objectValue
        let steer = object["steer"]?.objectValue.flatMap { steer -> QueuedTurnSteer? in
            guard let steerID = nonEmpty(steer["steerId"]), let clientSteerID = nonEmpty(steer["clientSteerId"]) else { return nil }
            return QueuedTurnSteer(steerID: steerID, clientSteerID: clientSteerID, owned: steer["owned"] == .bool(true))
        }
        return QueuedTurnReceipt(
            queuedTurnID: id,
            clientRequestID: clientRequestID,
            conversationID: conversationID,
            parentMessageID: parentMessageID,
            text: text,
            fileIDs: object["files"]?.arrayValue?.compactMap { nonEmpty($0.objectValue?["file_id"]) },
            status: status,
            revision: revision,
            position: object["position"]?.intValue,
            priority: object["priority"] == .bool(true),
            expectedPredecessorCreatedAt: timestamp(object["expectedPredecessorCreatedAt"]),
            effectivePredecessorCreatedAt: timestamp(object["effectivePredecessorCreatedAt"]),
            generationCreatedAt: timestamp(object["generationCreatedAt"]),
            userMessageID: object["userMessageId"]?.stringValue,
            responseMessageID: object["responseMessageId"]?.stringValue,
            rootPredecessor: object["rootPredecessor"] == .bool(true),
            failureCode: failure?["code"]?.stringValue,
            failureMessage: failure?["message"]?.stringValue,
            steer: steer,
            createdAt: createdAt,
            updatedAt: updatedAt
        )
    }

    private static func nonEmpty(_ value: JSONValue?) -> String? {
        guard let text = value?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
        return text
    }

    private static func timestamp(_ value: JSONValue?) -> Int64? {
        guard case let .number(number)? = value, number.isFinite, number >= 0, number < 9_007_199_254_740_992,
              number.rounded() == number else { return nil }
        return Int64(number)
    }

    private struct EnqueueBody: Encodable, Sendable {
        let request: QueuedTurnRequest

        init(_ request: QueuedTurnRequest) { self.request = request }

        enum CodingKeys: String, CodingKey {
            case conversationId, parentMessageId, clientRequestId, text, files, quotes, manualSkills
            case reasoningOverride, priority, expectedPredecessorCreatedAt
        }

        func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(request.conversationID, forKey: .conversationId)
            try container.encode(request.parentMessageID, forKey: .parentMessageId)
            try container.encode(request.clientRequestID, forKey: .clientRequestId)
            try container.encode(request.text, forKey: .text)
            if !request.files.isEmpty { try container.encode(request.files, forKey: .files) }
            if !request.quotes.isEmpty { try container.encode(request.quotes, forKey: .quotes) }
            if !request.manualSkills.isEmpty { try container.encode(request.manualSkills, forKey: .manualSkills) }
            try container.encodeIfPresent(request.reasoningOverride, forKey: .reasoningOverride)
            if request.priority { try container.encode(true, forKey: .priority) }
            try container.encodeIfPresent(request.expectedPredecessorCreatedAt, forKey: .expectedPredecessorCreatedAt)
        }
    }
}
