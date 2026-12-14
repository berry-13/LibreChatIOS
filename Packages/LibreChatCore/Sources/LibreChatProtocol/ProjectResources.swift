import Foundation
import LibreChatDomain

/// `GET /api/projects/:id/files` entry, and the file records of the
/// available-files page (a `TFile`, read for the same few fields).
public struct LibreChatProjectFileDTO: Decodable, Equatable, Sendable {
    public var fileID: String?
    public var filename: String?
    public var type: String?
    public var bytes: Int?
    public var availability: String?

    private enum CodingKeys: String, CodingKey {
        case fileID = "file_id"
        case filename, type, bytes, availability
    }

    /// Listed project files say whether they are usable; available files are
    /// usable by definition.
    public func domainModel(defaultAvailable: Bool) -> ChatProjectFile? {
        guard let fileID = fileID?.trimmingCharacters(in: .whitespacesAndNewlines), !fileID.isEmpty else {
            return nil
        }
        return ChatProjectFile(
            fileID: fileID,
            filename: filename,
            mimeType: type,
            bytes: bytes,
            isAvailable: availability.map { $0 == "ready" } ?? defaultAvailable
        )
    }
}

public struct LibreChatProjectAvailableFilesDTO: Decodable, Equatable, Sendable {
    public var files: [LibreChatProjectFileDTO]
    public var nextCursor: String?
}

private struct ProjectFileAddRequestDTO: Encodable, Sendable {
    var fileID: String
    private enum CodingKeys: String, CodingKey { case fileID = "file_id" }
}

public enum LibreChatProjectResourcesAPI {
    /// Matches the server's cap on one available-files page.
    public static let availablePageSize = 50

    public static func files(id: ProjectID) throws -> APIRequest<[LibreChatProjectFileDTO]> {
        APIRequest(
            path: try path(id, "files"),
            pathComponents: ["api", "projects", id.rawValue, "files"]
        )
    }

    public static func availableFiles(
        id: ProjectID,
        search: String?,
        cursor: String?
    ) throws -> APIRequest<LibreChatProjectAvailableFilesDTO> {
        var queryItems = [URLQueryItem(name: "limit", value: String(availablePageSize))]
        if let search = search?.trimmingCharacters(in: .whitespacesAndNewlines), !search.isEmpty {
            queryItems.append(URLQueryItem(name: "search", value: search))
        }
        if let cursor, !cursor.isEmpty {
            queryItems.append(URLQueryItem(name: "cursor", value: cursor))
        }
        return APIRequest(
            path: try path(id, "files/available"),
            pathComponents: ["api", "projects", id.rawValue, "files", "available"],
            queryItems: queryItems
        )
    }

    public static func addFile(id: ProjectID, fileID: String) throws -> APIRequest<LibreChatProjectDTO> {
        try APIRequest(
            path: try path(id, "files"),
            pathComponents: ["api", "projects", id.rawValue, "files"],
            body: ProjectFileAddRequestDTO(fileID: fileID)
        )
    }

    public static func removeFile(id: ProjectID, fileID: String) throws -> APIRequest<LibreChatProjectDTO> {
        guard !fileID.isEmpty, fileID != ".", fileID != ".." else {
            throw LibreChatProtocolError.encoding("The file identifier is not path safe.")
        }
        return APIRequest(
            method: .delete,
            path: try path(id, "files/\(fileID)"),
            pathComponents: ["api", "projects", id.rawValue, "files", fileID],
            retryPolicy: .never
        )
    }

    private static func path(_ id: ProjectID, _ suffix: String) throws -> String {
        guard !id.rawValue.isEmpty, id.rawValue != ".", id.rawValue != ".." else {
            throw LibreChatProtocolError.encoding("The project identifier is not path safe.")
        }
        return "api/projects/\(id.rawValue)/\(suffix)"
    }
}

/// `startupConfig.projects`, with the web's defaults when a field is absent.
public struct ChatProjectLimits: Equatable, Sendable {
    public var maxInstructionsLength: Int
    public var maxFiles: Int
    public var fileSizeLimitMB: Double?
    public var totalSizeLimitMB: Double?

    public init(_ projects: JSONValue?) {
        guard case let .object(object)? = projects else {
            self.init(maxInstructionsLength: 16_000, maxFiles: 50)
            return
        }
        var files: [String: JSONValue] = [:]
        if case let .object(value)? = object["files"] { files = value }
        self.init(
            maxInstructionsLength: object["maxInstructionsLength"]?.intValue ?? 16_000,
            maxFiles: object["maxFiles"]?.intValue ?? 50,
            fileSizeLimitMB: files["fileSizeLimit"]?.doubleValue,
            totalSizeLimitMB: files["totalSizeLimit"]?.doubleValue
        )
    }

    public init(maxInstructionsLength: Int, maxFiles: Int, fileSizeLimitMB: Double? = nil, totalSizeLimitMB: Double? = nil) {
        self.maxInstructionsLength = maxInstructionsLength
        self.maxFiles = maxFiles
        self.fileSizeLimitMB = fileSizeLimitMB
        self.totalSizeLimitMB = totalSizeLimitMB
    }
}

public enum ChatProjectErrors {
    /// A 409 keeps its `code`; other refusals reach the app as a status and
    /// the server's fixed message, which names the same refusal.
    static func code(of error: Error) -> String? {
        if case let LibreChatProtocolError.generationConflict(details) = error { return details.code }
        if case let LibreChatProtocolError.httpStatus(_, message, _) = error {
            switch message {
            case "Project files are turned off": return "CHAT_PROJECT_FILES_OFF"
            case "Project file too large": return "CHAT_PROJECT_FILE_TOO_LARGE"
            case "Project file type not allowed": return "CHAT_PROJECT_FILE_TYPE"
            default: return nil
            }
        }
        return nil
    }

    /// An edit based on an older revision of the project.
    public static func isConflict(_ error: Error) -> Bool {
        code(of: error) == "CHAT_PROJECT_CONFLICT"
    }

    /// The web's `getAssociationErrorMessage`: a named project limit, or the
    /// file-count limit for any other 409.
    public static func addFileMessage(_ error: Error, limits: ChatProjectLimits) -> String {
        func size(_ value: Double?) -> String {
            value.map { $0.rounded() == $0 ? String(Int($0)) : String($0) } ?? ""
        }
        switch code(of: error) {
        case "CHAT_PROJECT_FILES_OFF":
            return "Project files are turned off."
        case "CHAT_PROJECT_FILE_TOO_LARGE":
            return "This file is larger than the \(size(limits.fileSizeLimitMB)) MB allowed for project files."
        case "CHAT_PROJECT_FILE_TYPE":
            return "This file type cannot be added to a project."
        case "CHAT_PROJECT_CONFLICT":
            return "This project changed while the file was being added. Try again."
        case "CHAT_PROJECT_STORAGE_LIMIT":
            return "This project has reached its \(size(limits.totalSizeLimitMB)) MB storage limit."
        case .some:
            return "This project can use up to \(limits.maxFiles) reference files."
        case nil:
            if case LibreChatProtocolError.httpStatus(409, _, _) = error {
                return "This project can use up to \(limits.maxFiles) reference files."
            }
            return "Could not add this file to the project."
        }
    }
}
