import Foundation
import LibreChatDomain

/// `POST /api/convos/{seen,unread}`: the per-user read state behind the
/// sidebar's unread dot.
public enum LibreChatConversationReadStateAPI {
    /// Acknowledges the reply the client had on screen. Naming it keeps a
    /// newer reply saved from another device unread; the server answers
    /// `modified: false` then.
    public static func markSeen(
        conversationID: ConversationID,
        lastResponseAt: Date?
    ) throws -> APIRequest<SeenResultDTO> {
        try APIRequest(
            method: .post,
            path: "api/convos/seen",
            body: ConversationManagementRequestDTO(
                arg: ReadStateArgumentDTO(
                    conversationID: conversationID.rawValue,
                    lastResponseAt: lastResponseAt.map(timestamp)
                )
            ),
            // The stamp is server side and the write idempotent.
            retryPolicy: .idempotent(maximumAttempts: 2)
        )
    }

    public static func markUnread(conversationID: ConversationID) throws -> APIRequest<UnreadResultDTO> {
        try APIRequest(
            method: .post,
            path: "api/convos/unread",
            body: ConversationManagementRequestDTO(
                arg: ReadStateArgumentDTO(conversationID: conversationID.rawValue, lastResponseAt: nil)
            ),
            retryPolicy: .never
        )
    }

    /// Rounds to the millisecond the server stored. Formatting the binary
    /// value directly can truncate .123 to .122, an instant before the reply,
    /// which the server would refuse to acknowledge.
    static func timestamp(_ date: Date) -> String {
        let milliseconds = Int64((date.timeIntervalSince1970 * 1000).rounded())
        let (seconds, remainder) = milliseconds.quotientAndRemainder(dividingBy: 1000)
        let whole = ISO8601DateFormatter().string(from: Date(timeIntervalSince1970: TimeInterval(seconds)))
        return String(whole.dropLast()) + String(format: ".%03dZ", Int(remainder))
    }
}

struct ReadStateArgumentDTO: Encodable, Sendable {
    let conversationID: String
    let lastResponseAt: String?

    private enum CodingKeys: String, CodingKey {
        case conversationID = "conversationId"
        case lastResponseAt
    }
}

public struct SeenResultDTO: Decodable, Equatable, Sendable {
    public let modified: Bool
}

public struct UnreadResultDTO: Decodable, Equatable, Sendable {
    public let modified: Bool
    public let lastResponseAt: String?

    /// The new reply stamp to compare with, when the flag landed.
    public var responseDate: Date? {
        lastResponseAt.flatMap(LibreChatConversationDTO.date)
    }
}
