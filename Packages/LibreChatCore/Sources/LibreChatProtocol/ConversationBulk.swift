import Foundation

/// The web's Data controls actions that act on every chat at once.
public enum LibreChatConversationBulkAPI {
    /// `POST /api/convos/archive/all`: archives every visible chat.
    public static func archiveAll() -> APIRequest<ArchiveAllResultDTO> {
        APIRequest(method: .post, path: "api/convos/archive/all", retryPolicy: .never)
    }

    /// `DELETE /api/convos/all`: deletes every chat and its shared links.
    public static func deleteAll() -> APIRequest<EmptyResponse> {
        APIRequest(method: .delete, path: "api/convos/all", retryPolicy: .never)
    }
}

public struct ArchiveAllResultDTO: Decodable, Equatable, Sendable {
    public let archivedCount: Int?
}
