import Foundation

/// `GET /api/files/catalog`: the composer's library of files already
/// uploaded, newest first, filtered and paged by the server.
public enum LibreChatFileCatalogAPI {
    public enum View: String, CaseIterable, Sendable {
        case all
        case images
        case documents
    }

    public static func page(
        search: String,
        view: View,
        cursor: String? = nil
    ) -> APIRequest<FileCatalogPageDTO> {
        var query = [
            URLQueryItem(name: "search", value: search),
            URLQueryItem(name: "view", value: view.rawValue),
        ]
        if let cursor { query.append(URLQueryItem(name: "cursor", value: cursor)) }
        return APIRequest(
            path: "api/files/catalog",
            pathComponents: ["api", "files", "catalog"],
            queryItems: query
        )
    }
}

public struct FileCatalogPageDTO: Decodable, Sendable {
    public let files: [LibreChatFileDTO]
    public let nextCursor: String?
}
