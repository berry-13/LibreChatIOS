import Foundation
import LibreChatDomain

/// `/api/messages/playground/:conversationId`: playground mode inserts a user
/// or assistant message after any message in a chat's history. The new
/// message takes over that message's replies. Only offered when the
/// deployment sets `interface.playground`.
public enum LibreChatPlaygroundAPI {
    public static func state(conversationID: ConversationID) -> APIRequest<PlaygroundStateDTO> {
        APIRequest(
            path: "api/messages/playground/\(conversationID.rawValue)",
            pathComponents: ["api", "messages", "playground", conversationID.rawValue],
            retryPolicy: .idempotent(maximumAttempts: 1)
        )
    }

    /// 409 carries a `code` (see `PlaygroundRefusal`); 403 means the
    /// assistant selection is not one the user may speak as.
    public static func insert(
        conversationID: ConversationID,
        change: PlaygroundInsertDTO
    ) throws -> APIRequest<PlaygroundInsertResultDTO> {
        try APIRequest(
            method: .post,
            path: "api/messages/playground/\(conversationID.rawValue)",
            pathComponents: ["api", "messages", "playground", conversationID.rawValue],
            body: change,
            retryPolicy: .never
        )
    }
}

public struct PlaygroundStateDTO: Decodable, Equatable, Sendable {
    /// The history revision an insert must name, so a change made elsewhere
    /// in the meantime is refused instead of overwritten.
    public let revision: String?
    /// Why the history cannot be changed right now, when it cannot.
    public let reason: String?
    /// Messages a saved summary already includes; nothing can be inserted after them.
    public let covered: [String]

    public init(revision: String?, reason: String?, covered: [String]) {
        self.revision = revision
        self.reason = reason
        self.covered = covered
    }
}

public struct PlaygroundInsertDTO: Encodable, Equatable, Sendable {
    public enum Role: String, Encodable, Sendable {
        case user
        case assistant
    }

    public struct Selection: Encodable, Equatable, Sendable {
        public let endpoint: String
        public let model: String
        public let spec: String?

        public init(endpoint: String, model: String, spec: String?) {
            self.endpoint = endpoint
            self.model = model
            self.spec = spec
        }
    }

    public let requestId: String
    public let revision: String?
    public let role: Role
    public let text: String
    public let action = "insert"
    /// Who the assistant message is from; user messages carry none.
    public let selection: Selection?
    public let parentMessageId: String

    public init(
        requestID: UUID = UUID(),
        revision: String?,
        role: Role,
        text: String,
        selection: Selection?,
        parentMessageID: MessageID
    ) {
        requestId = requestID.uuidString.lowercased()
        self.revision = revision
        self.role = role
        self.text = text
        self.selection = role == .assistant ? selection : nil
        parentMessageId = parentMessageID.rawValue
    }

    private enum CodingKeys: String, CodingKey {
        case requestId, revision, role, text, action, selection, parentMessageId
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(requestId, forKey: .requestId)
        // The server requires the key, null included.
        try container.encode(revision, forKey: .revision)
        try container.encode(role, forKey: .role)
        try container.encode(text, forKey: .text)
        try container.encode(action, forKey: .action)
        try container.encodeIfPresent(selection, forKey: .selection)
        try container.encode(parentMessageId, forKey: .parentMessageId)
    }
}

public struct PlaygroundInsertResultDTO: Decodable, Equatable, Sendable {
    public let messageId: String
}

/// The web's wording for each reason the history cannot be changed.
public enum PlaygroundRefusal {
    public static func message(for code: String?) -> String {
        switch code {
        case "playground_stale":
            "The conversation changed. Review the current branch and try again."
        case "conversation_busy":
            "Wait for the response to finish before changing conversation history."
        case "compaction_history_locked":
            "A saved summary includes this turn. Choose a later turn."
        case "assistants_history_locked":
            "This conversation is read-only because its endpoint is no longer available. You can still export it."
        case "agent_history_locked":
            "This agent thread is read-only. Its messages are part of the agent’s execution history."
        default:
            "The message could not be saved. Your changes are still in the editor."
        }
    }
}
