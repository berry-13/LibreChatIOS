import Foundation
import LibreChatDomain

/// One file bundled with a skill, besides its `SKILL.md`.
public struct LibreChatSkillFileDTO: Decodable, Equatable, Identifiable, Sendable {
    public var id: String
    public var relativePath: String
    /// The stored revision; a replacement names it so a newer one is not overwritten.
    public var fileID: String?
    public var mimeType: String?
    public var bytes: Int?

    private enum CodingKeys: String, CodingKey {
        case id = "_id"
        case relativePath
        case fileID = "file_id"
        case mimeType, bytes
    }
}

public struct LibreChatSkillFilesDTO: Decodable, Equatable, Sendable {
    public var files: [LibreChatSkillFileDTO]
}

/// A file's text, or a note that it is binary and cannot be shown as text.
public struct LibreChatSkillFileContentDTO: Decodable, Equatable, Sendable {
    public var isBinary: Bool
    public var content: String?
    /// The revision this content was read from.
    public var fileId: String?
}

/// The stored file an upload returns; `file_id` is its new revision.
public struct LibreChatSkillFileRevisionDTO: Decodable, Equatable, Sendable {
    public var fileID: String?

    private enum CodingKeys: String, CodingKey {
        case fileID = "file_id"
    }
}

public enum LibreChatSkillFilesAPI {
    /// The largest file the app reads into memory to send.
    public static let maximumFileBytes = 25 * 1024 * 1024

    public static func files(skillID: SkillID) -> APIRequest<LibreChatSkillFilesDTO> {
        APIRequest(
            path: "api/skills/\(skillID.rawValue)/files",
            pathComponents: ["api", "skills", skillID.rawValue, "files"],
            retryPolicy: .idempotent(maximumAttempts: 2)
        )
    }

    public static func content(skillID: SkillID, relativePath: String) throws -> APIRequest<LibreChatSkillFileContentDTO> {
        APIRequest(
            path: "api/skills/\(skillID.rawValue)/files/\(relativePath)",
            pathComponents: try filePath(skillID: skillID, relativePath: relativePath),
            retryPolicy: .idempotent(maximumAttempts: 2)
        )
    }

    /// Adds a file, or replaces one when `expectedFileID` names the revision
    /// being replaced; the server refuses a replacement of a newer revision.
    public static func upload(
        skillID: SkillID,
        relativePath: String,
        data: Data,
        mimeType: String,
        expectedFileID: String? = nil,
        boundary: String = "LibreChatSkill-\(UUID().uuidString)"
    ) throws -> APIRequest<LibreChatSkillFileRevisionDTO> {
        // Replacing a text file may intentionally empty it; a new file may not be empty.
        guard expectedFileID != nil || !data.isEmpty else {
            throw LibreChatProtocolError.unsupported("The file is empty.")
        }
        let components = try filePath(skillID: skillID, relativePath: relativePath)
        var fields = [("relativePath", relativePath)]
        if let expectedFileID { fields.append(("expectedFileId", expectedFileID)) }
        return try multipart(
            path: "api/skills/\(skillID.rawValue)/files",
            pathComponents: expectedFileID == nil ? ["api", "skills", skillID.rawValue, "files"] : components,
            fields: fields,
            filename: (relativePath as NSString).lastPathComponent,
            mimeType: mimeType,
            data: data,
            boundary: boundary
        )
    }

    public static func delete(skillID: SkillID, relativePath: String) throws -> APIRequest<EmptyResponse> {
        APIRequest(
            method: .delete,
            path: "api/skills/\(skillID.rawValue)/files/\(relativePath)",
            pathComponents: try filePath(skillID: skillID, relativePath: relativePath),
            retryPolicy: .never
        )
    }

    /// `POST /api/skills/import`: a `.md`, `.zip` or `.skill` file becomes a skill.
    public static func importSkill(
        data: Data,
        filename: String,
        boundary: String = "LibreChatSkill-\(UUID().uuidString)"
    ) throws -> APIRequest<EmptyResponse> {
        guard !data.isEmpty else { throw LibreChatProtocolError.unsupported("The file is empty.") }
        let isMarkdown = (filename as NSString).pathExtension.lowercased() == "md"
        return try multipart(
            path: "api/skills/import",
            pathComponents: ["api", "skills", "import"],
            fields: [],
            filename: filename,
            mimeType: isMarkdown ? "text/markdown" : "application/zip",
            data: data,
            boundary: boundary
        )
    }

    /// Installs a skill from a public GitHub repository. A repository holding
    /// several answers with the choices, and saves nothing until one is sent
    /// back as `selection`.
    public static func installFromGitHub(
        source: String,
        selection: SkillRepositoryChoices.Selection? = nil
    ) throws -> APIRequest<SkillRepositoryChoices> {
        APIRequest(
            method: .post,
            path: "api/skills/import/github",
            headers: ["Content-Type": "application/json"],
            body: try JSONEncoder().encode(GitHubSkillBody(source: source, selection: selection)),
            retryPolicy: .never
        )
    }

    /// The web's words for the route's error codes.
    public static func gitHubFailureText(_ code: String?) -> String {
        switch code {
        case "github_import_busy": "Too many installs right now. Try again shortly."
        case "invalid_skill_source": "Enter owner/repo, a GitHub URL, or a skills add command."
        case "skill_not_found": "No matching SKILL.md found. Check the repository or skill name."
        case "skill_download_failed":
            "Couldn't download the repository. Check that it's public and within the upload limit."
        case "A skill with this name already exists": "A skill with this name already exists."
        default: "Couldn't install this skill. Check its files and try again."
        }
    }

    /// Nested paths travel as separate segments, which the server's wildcard
    /// route reads back as one path. Traversal segments are refused here.
    static func filePath(skillID: SkillID, relativePath: String) throws -> [String] {
        let segments = relativePath.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard !segments.isEmpty, !segments.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." }) else {
            throw LibreChatProtocolError.encoding("The file path is invalid.")
        }
        return ["api", "skills", skillID.rawValue, "files"] + segments
    }

    private static func multipart<Response: Decodable & Sendable>(
        path: String,
        pathComponents: [String],
        fields: [(String, String)],
        filename: String,
        mimeType: String,
        data: Data,
        boundary: String
    ) throws -> APIRequest<Response> {
        guard data.count <= maximumFileBytes else { throw LibreChatProtocolError.unsupported("The file is too large.") }
        var body = Data()
        for (name, value) in fields {
            body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"\r\n\r\n\(value)\r\n".utf8))
        }
        let encodedName = LibreChatConversationImportAPI.encodedFilename(filename)
        body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"\(encodedName)\"\r\n".utf8))
        body.append(Data("Content-Type: \(mimeType)\r\n\r\n".utf8))
        body.append(data)
        body.append(Data("\r\n--\(boundary)--\r\n".utf8))
        let multipart: Data? = body
        return APIRequest(
            method: .post,
            path: path,
            pathComponents: pathComponents,
            headers: ["Content-Type": "multipart/form-data; boundary=\(boundary)"],
            body: multipart,
            authorization: .bearer,
            retryPolicy: .never
        )
    }
}

/// The answer to a GitHub install: `choices` when one must be picked, and
/// neither field once the skill is saved.
public struct SkillRepositoryChoices: Decodable, Equatable, Sendable {
    public struct Choice: Decodable, Equatable, Sendable, Identifiable {
        public var name: String
        public var path: String
        public var id: String { path }
    }

    public struct Selection: Encodable, Equatable, Sendable {
        public var commit: String
        public var path: String

        public init(commit: String, path: String) {
            self.commit = commit
            self.path = path
        }
    }

    public var commit: String?
    public var choices: [Choice]?
}

private struct GitHubSkillBody: Encodable {
    let source: String
    let selection: SkillRepositoryChoices.Selection?
}
