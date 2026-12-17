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
    /// `projects.files.supportedMimeTypes`, regular expressions as on the web.
    public var supportedMimeTypes: [String]?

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
        supportedMimeTypes = files["supportedMimeTypes"]?.arrayValue?.compactMap(\.stringValue)
    }

    /// The web's `getFileLimitMessage`: the limit a file breaks, checked
    /// before it is uploaded.
    public func refusal(byteCount: Int64, mimeType: String) -> String? {
        if let fileSizeLimitMB, Double(byteCount) > fileSizeLimitMB * 1_048_576 {
            return "This file is larger than the \(Self.format(fileSizeLimitMB)) MB allowed for project files."
        }
        if let supportedMimeTypes {
            let matches = supportedMimeTypes.contains { pattern in
                guard let regex = try? NSRegularExpression(pattern: pattern) else { return false }
                return regex.firstMatch(in: mimeType, range: NSRange(mimeType.startIndex..., in: mimeType)) != nil
            }
            if !matches { return "This file type cannot be added to a project." }
        }
        return nil
    }

    static func format(_ value: Double) -> String {
        value.rounded() == value ? String(Int(value)) : String(value)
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
            value.map(ChatProjectLimits.format) ?? ""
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

/// The web's project upload (`ProjectResources.runUpload`): a file-search
/// message file on the agents endpoint, then an add to the project.
public enum LibreChatProjectUpload {
    public static func request(boundary: String) -> APIRequest<LibreChatFileDTO> {
        APIRequest(
            method: .post,
            path: "api/files",
            pathComponents: ["api", "files"],
            headers: ["Content-Type": "multipart/form-data; boundary=\(boundary)"],
            retryPolicy: .never
        )
    }

    /// Streams the multipart body to `bodyURL`, fields first so the server
    /// reads them before the file.
    public static func writeBody(
        from fileURL: URL,
        filename: String,
        mimeType: String,
        fileID: String,
        boundary: String,
        to bodyURL: URL,
        agent: (id: AgentID, purpose: AgentFilePurpose)? = nil
    ) throws {
        let destination: [(String, String)]
        if let agent {
            guard !agent.id.rawValue.isEmpty,
                  agent.id.rawValue.rangeOfCharacter(from: .controlCharacters) == nil,
                  mimeType.range(of: #"^[a-zA-Z0-9.+_-]+/[a-zA-Z0-9.+_-]+$"#, options: .regularExpression) != nil
            else { throw LibreChatProtocolError.invalidResponse }
            // Agent resources are linked by the upload itself. A message
            // attachment would leave the file out of the agent's resources.
            destination = [("agent_id", agent.id.rawValue), ("tool_resource", agent.purpose.rawValue)]
        } else {
            destination = [("message_file", "true"), ("tool_resource", "file_search")]
        }
        try Data().write(to: bodyURL)
        let handle = try FileHandle(forWritingTo: bodyURL)
        defer { try? handle.close() }
        var head = Data()
        for (name, value) in [
            ("file_id", fileID),
            ("endpoint", "agents"),
        ] + destination {
            head.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"\r\n\r\n\(value)\r\n".utf8))
        }
        let encoded = filename.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? filename
        head.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"\(encoded)\"\r\n".utf8))
        head.append(Data("Content-Type: \(mimeType)\r\n\r\n".utf8))
        try handle.write(contentsOf: head)
        let source = try FileHandle(forReadingFrom: fileURL)
        defer { try? source.close() }
        while let chunk = try source.read(upToCount: 1_048_576), !chunk.isEmpty {
            try handle.write(contentsOf: chunk)
        }
        try handle.write(contentsOf: Data("\r\n--\(boundary)--\r\n".utf8))
    }

    /// The web's `isEligibleFile`: embedded for search, stored as a message
    /// attachment, and not expired.
    public static func isSearchable(_ file: LibreChatFileDTO, now: Date = Date()) -> Bool {
        guard file.embedded == true, file.context == "message_attachment" else { return false }
        guard let expiredAt = file.expiredAt else { return true }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let date = formatter.date(from: expiredAt) ?? ISO8601DateFormatter().date(from: expiredAt)
        return date.map { $0 > now } ?? true
    }
}
