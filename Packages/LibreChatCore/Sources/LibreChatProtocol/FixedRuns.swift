import Foundation
import LibreChatDomain

public struct FixedRunStop: Decodable, Sendable {
    public let conversationId: String
    public let paused: Bool
    private let stopRef: String
    private let expiresAt: Double

    public func stop(_ run: ScheduleRunDTO, now: Date = Date()) throws -> APIRequest<EmptyResponse> {
        guard conversationId == run.conversationId, !stopRef.isEmpty,
              expiresAt > now.timeIntervalSince1970 * 1000 else { throw LibreChatProtocolError.invalidResponse }
        return try APIRequest(path: "api/schedules/runs/\(run.id)/stop",
                              pathComponents: ["api", "schedules", "runs", run.id, "stop"],
                              headers: ["x-librechat-fixed-stop-token": stopRef],
                              body: ["conversationId": conversationId])
    }
}

public struct FixedRunPause: Decodable, Sendable {
    public let conversationId: String
    public let actionId: String
    public let agentId: String
    public let generationCreatedAt: Int64
    public let expiresAt: Double
    private let payload: JSONValue
    private let approvalRef: String
    private let streamRef: String

    public static func needsRefresh(_ frame: JSONValue?) -> Bool {
        frame?["final"]?.boolValue == true && frame?["reconcile"]?.boolValue == true
    }

    public func verified(for run: ScheduleRunDTO, now: Date = Date()) throws -> Self {
        guard run.conversationId == conversationId, interaction != nil else {
            throw LibreChatProtocolError.invalidResponse
        }
        _ = try headers(chat: conversationId, approval: false, now: now)
        return self
    }

    public var interaction: PendingInteraction? {
        LibreChatGenerationDecoder().pendingInteraction(from: .object([
            "conversationId": .string(conversationId), "payload": payload, "actionId": .string(actionId),
            "expiresAt": .number(expiresAt)
        ]))
    }

    public func headers(chat: String, approval: Bool, now: Date = Date()) throws -> [String: String] {
        guard conversationId == chat, !approvalRef.isEmpty, !streamRef.isEmpty,
              expiresAt > now.timeIntervalSince1970 * 1000 else { throw LibreChatProtocolError.invalidResponse }
        return approval ? ["x-librechat-fixed-approval-token": approvalRef]
                        : ["x-librechat-fixed-stream-token": streamRef]
    }
}

extension ScheduleRunDTO {
    public func stopStatus() -> APIRequest<FixedRunStop> {
        APIRequest(path: "api/schedules/runs/\(id)/stop",
                   pathComponents: ["api", "schedules", "runs", id, "stop"], retryPolicy: .never)
    }

    public func pausedAction() -> APIRequest<FixedRunPause> {
        APIRequest(path: "api/schedules/runs/\(id)/pause",
                   pathComponents: ["api", "schedules", "runs", id, "pause"], retryPolicy: .never)
    }
}
