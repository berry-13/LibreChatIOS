import Foundation

/// A background import. The server checks the export, waits for the user to
/// confirm, then saves the conversations.
public struct ConversationImportJob: Decodable, Equatable, Sendable {
    public var id: String
    /// `inspecting`, `ready`, `importing`, `cancelling`, `cancelled`,
    /// `completed` or `failed`.
    public var state: String
    public var total: Int
    public var imported: Int
    public var skipped: Int
    /// `invalid`, `limit`, `blocked`, `expired` or `failed`.
    public var error: String?

    public var isRunning: Bool {
        ["inspecting", "importing", "cancelling"].contains(state)
    }

    public var isFinished: Bool {
        ["cancelled", "completed", "failed"].contains(state)
    }

    public var failureText: String {
        switch error {
        case "invalid": "Could not read this export. Choose a valid ZIP or JSON file."
        case "limit": "The export exceeds the import limits."
        case "blocked": "Some content was blocked by your workspace."
        case "expired": "Preview expired. Choose the file again."
        default: "Import failed. Try the export again."
        }
    }
}

public struct ConversationImportStatus: Decodable, Equatable, Sendable {
    public var job: ConversationImportJob?
}

/// Exports the server can turn into conversations (LibreChat, ChatGPT,
/// Claude and the other formats it recognizes), sent as the multipart `file`
/// field. Background jobs take a JSON file or a ZIP archive. Older servers
/// only have `POST /api/convos/import`, which takes JSON and answers once
/// every conversation is saved.
public enum LibreChatConversationImportAPI {
    public static func importConversations(
        fileData: Data,
        filename: String,
        boundary: String = "LibreChatImport-\(UUID().uuidString)"
    ) throws -> APIRequest<EmptyResponse> {
        try upload(path: "api/convos/import", fileData: fileData, filename: filename, boundary: boundary)
    }

    public static func inspect(
        fileData: Data,
        filename: String,
        boundary: String = "LibreChatImport-\(UUID().uuidString)"
    ) throws -> APIRequest<ConversationImportJob> {
        try upload(path: "api/convos/import/jobs", fileData: fileData, filename: filename, boundary: boundary)
    }

    public static func status() -> APIRequest<ConversationImportStatus> {
        APIRequest(path: "api/convos/import/jobs")
    }

    /// `action` is `confirm`, `cancel` or `dismiss`.
    public static func update(jobID: String, action: String) throws -> APIRequest<ConversationImportStatus> {
        APIRequest(
            method: .post,
            path: "api/convos/import/jobs",
            pathComponents: ["api", "convos", "import", "jobs", jobID],
            headers: ["Content-Type": "application/json"],
            body: try JSONEncoder().encode(["action": action]),
            retryPolicy: .never
        )
    }

    private static func upload<Response: Decodable & Sendable>(
        path: String,
        fileData: Data,
        filename: String,
        boundary: String
    ) throws -> APIRequest<Response> {
        guard !fileData.isEmpty else {
            throw LibreChatProtocolError.unsupported("The file is empty.")
        }
        guard boundary.range(of: #"^[A-Za-z0-9._-]{1,128}$"#, options: .regularExpression) != nil else {
            throw LibreChatProtocolError.encoding("The multipart boundary is invalid.")
        }
        let type = filename.lowercased().hasSuffix(".zip") ? "application/zip" : "application/json"
        var body = Data()
        body.append(utf8: "--\(boundary)\r\n")
        body.append(utf8: 
            "Content-Disposition: form-data; name=\"file\"; filename=\"\(encodedFilename(filename))\"\r\n"
        )
        body.append(utf8: "Content-Type: \(type)\r\n\r\n")
        body.append(fileData)
        body.append(utf8: "\r\n--\(boundary)--\r\n")
        // Typed as raw bytes so the multipart body is sent as is, not
        // encoded as JSON.
        let multipart: Data? = body
        return APIRequest(
            method: .post,
            path: path,
            headers: ["Content-Type": "multipart/form-data; boundary=\(boundary)"],
            body: multipart,
            authorization: .bearer,
            // A replay would import the same conversations twice.
            retryPolicy: .never
        )
    }

    /// The largest export the app reads into memory to send.
    public static let maximumFileBytes = 100 * 1024 * 1024

    /// The web encodes the name with `encodeURIComponent`, which also keeps
    /// quotes and line breaks out of the part header.
    static func encodedFilename(_ filename: String) -> String {
        let name = filename.isEmpty ? "File" : filename
        var allowed = CharacterSet.alphanumerics.intersection(.init(charactersIn: Unicode.Scalar(0)...Unicode.Scalar(127)))
        allowed.insert(charactersIn: "-_.!~*'()")
        return name.addingPercentEncoding(withAllowedCharacters: allowed) ?? "File"
    }
}

private extension Data {
    mutating func append(utf8 string: String) {
        append(contentsOf: Array(string.utf8))
    }
}
