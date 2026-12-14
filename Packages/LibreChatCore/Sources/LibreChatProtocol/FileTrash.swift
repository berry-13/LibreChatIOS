import Foundation

/// `/api/files/trash`: deleting a file from the library moves it to Trash,
/// where it can be restored until the server purges it.
public enum LibreChatFileTrashAPI {
    /// 204 when moved, 404 when the file is gone or already trashed.
    public static func moveToTrash(fileID: String) -> APIRequest<EmptyResponse> {
        APIRequest(
            method: .post,
            path: "api/files/trash/\(fileID)",
            pathComponents: ["api", "files", "trash", fileID],
            retryPolicy: .never
        )
    }

    public static func restore(fileID: String) -> APIRequest<EmptyResponse> {
        APIRequest(
            method: .post,
            path: "api/files/trash/\(fileID)/restore",
            pathComponents: ["api", "files", "trash", fileID, "restore"],
            retryPolicy: .never
        )
    }

    /// Deletes a trashed file permanently.
    public static func purge(fileID: String) -> APIRequest<EmptyResponse> {
        APIRequest(
            method: .delete,
            path: "api/files/trash/\(fileID)",
            pathComponents: ["api", "files", "trash", fileID],
            retryPolicy: .never
        )
    }

    /// Newest trashed first, with opaque cursors (`paged=true`), as the web asks.
    public static func list(cursor: String? = nil) -> APIRequest<TrashPageDTO> {
        var query = [URLQueryItem(name: "paged", value: "true")]
        if let cursor { query.append(URLQueryItem(name: "cursor", value: cursor)) }
        return APIRequest(
            path: "api/files/trash",
            queryItems: query,
            retryPolicy: .idempotent(maximumAttempts: 2)
        )
    }
}

public struct TrashPageDTO: Decodable, Equatable, Sendable {
    public let files: [TrashedFileDTO]
    public let nextCursor: String?
    public let total: Int?
}

public struct TrashedFileDTO: Decodable, Equatable, Sendable, Identifiable {
    public let fileID: String
    public let filename: String?
    public let originalName: String?
    public let bytes: Int64?
    public let type: String?
    public let trashedAt: String?
    public let purgeAfter: String?

    public var id: String { fileID }

    /// The name the web shows: the original upload name when present.
    public var displayName: String {
        [originalName, filename].compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty } ?? "Unnamed file"
    }

    /// When the server deletes it for good.
    public var purgeDate: Date? {
        purgeAfter.flatMap { value in
            let fractional = ISO8601DateFormatter()
            fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            return fractional.date(from: value) ?? ISO8601DateFormatter().date(from: value)
        }
    }

    private enum CodingKeys: String, CodingKey {
        case fileID = "file_id"
        case filename, originalName, bytes, type, trashedAt, purgeAfter
    }
}
