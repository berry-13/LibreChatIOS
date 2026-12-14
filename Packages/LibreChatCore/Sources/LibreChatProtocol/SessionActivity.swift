import Foundation
import LibreChatDomain

/// A conversation's delegated work, as the web's Session panel lists it:
/// subagent threads (`/convos/:id/subagents`) and background tool tasks
/// (`/convos/:id/background-tasks`).
public enum LibreChatSessionActivityAPI {
    public static func subagents(conversationID: ConversationID) -> APIRequest<ParentSubagentIndexDTO> {
        APIRequest(
            path: "api/convos/\(conversationID.rawValue)/subagents",
            pathComponents: ["api", "convos", conversationID.rawValue, "subagents"]
        )
    }

    /// One page of a child thread's messages, oldest first; `cursor` reads the page before.
    public static func threadMessages(
        conversationID: ConversationID,
        threadID: String,
        cursor: String? = nil,
        limit: Int = 50
    ) -> APIRequest<SubagentThreadMessagesPageDTO> {
        var query = [URLQueryItem(name: "limit", value: String(limit))]
        if let cursor { query.append(URLQueryItem(name: "cursor", value: cursor)) }
        return APIRequest(
            path: "api/convos/\(conversationID.rawValue)/subagents/\(threadID)/messages",
            pathComponents: ["api", "convos", conversationID.rawValue, "subagents", threadID, "messages"],
            queryItems: query
        )
    }

    public static func backgroundTasks(conversationID: ConversationID) -> APIRequest<BackgroundTaskIndexDTO> {
        APIRequest(
            path: "api/convos/\(conversationID.rawValue)/background-tasks",
            pathComponents: ["api", "convos", conversationID.rawValue, "background-tasks"]
        )
    }

    /// No IDs cancels every running task in the conversation.
    public static func cancelBackgroundTasks(
        conversationID: ConversationID,
        taskIDs: [String]?
    ) throws -> APIRequest<BackgroundTaskCancelResponseDTO> {
        try APIRequest(
            method: .post,
            path: "api/convos/\(conversationID.rawValue)/background-tasks/cancel",
            pathComponents: ["api", "convos", conversationID.rawValue, "background-tasks", "cancel"],
            body: BackgroundTaskCancelRequestDTO(taskIds: taskIDs),
            // Requesting cancellation again answers `already_requested`.
            retryPolicy: .idempotent(maximumAttempts: 2)
        )
    }
}

public struct ParentSubagentIndexDTO: Decodable, Equatable, Sendable {
    public let children: [ParentSubagentSummaryDTO]
    public let childrenTruncated: Bool?
}

public struct ParentSubagentSummaryDTO: Decodable, Equatable, Sendable, Identifiable {
    public let threadId: String
    public let parentMessageId: String
    public let subagentType: String
    public let title: String
    public let status: String
    public let updatedAt: String?

    public var id: String { threadId }

    /// The web's status wording.
    public var statusLabel: String {
        switch status {
        case "dispatched": "Dispatched"
        case "running": "Running"
        case "completed": "Completed"
        case "failed": "Failed"
        case "interrupted": "Interrupted"
        case "cancelled": "Cancelled"
        default: status.capitalized
        }
    }

    public var isActive: Bool { status == "dispatched" || status == "running" }
}

public struct SubagentThreadMessagesPageDTO: Decodable, Sendable {
    public let messages: [LibreChatMessageDTO]
    public let earlier: String?
}

public struct BackgroundTaskIndexDTO: Decodable, Equatable, Sendable {
    public let tasks: [BackgroundTaskSummaryDTO]
    /// False when the server could not list every task.
    public let complete: Bool?
    /// Whether the deployment lets users cancel ordinary tools.
    public let cancellable: Bool

    public init(tasks: [BackgroundTaskSummaryDTO], complete: Bool?, cancellable: Bool) {
        self.tasks = tasks
        self.complete = complete
        self.cancellable = cancellable
    }
}

public struct BackgroundTaskSummaryDTO: Decodable, Equatable, Sendable, Identifiable {
    public let taskId: String
    public let toolName: String
    public let status: String
    public let cancellationRequested: Bool
    public let startedAt: String
    public let settledAt: String?
    public let delivery: String?

    public var id: String { taskId }
    public var isRunning: Bool { status == "running" }

    public var statusLabel: String {
        switch status {
        case "running": cancellationRequested ? "Stopping…" : "Running"
        case "completed":
            switch delivery {
            case "pending": "Completed · Result pending"
            case "failed": "Completed · Result not delivered"
            default: "Completed"
            }
        case "error": "Failed"
        case "cancelled": "No longer running"
        default: status.capitalized
        }
    }
}

struct BackgroundTaskCancelRequestDTO: Encodable, Sendable {
    let taskIds: [String]?

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encodeIfPresent(taskIds, forKey: .taskIds)
    }

    private enum CodingKeys: String, CodingKey { case taskIds }
}

public struct BackgroundTaskCancelResponseDTO: Decodable, Equatable, Sendable {
    public struct Result: Decodable, Equatable, Sendable {
        public let taskId: String
        public let status: String
    }

    public let results: [Result]
}
