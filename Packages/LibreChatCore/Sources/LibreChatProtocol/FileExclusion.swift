import Foundation
import LibreChatDomain

/// `/api/convos/:id/files/exclusion`: files a conversation leaves out of its
/// later turns. A file left out stays on the message that carried it; it is
/// only no longer sent to the model or handed to its tools.
public enum LibreChatFileExclusionAPI {
    /// A conversation that is not the caller's reads as one leaving nothing out.
    public static func read(conversationID: ConversationID) -> APIRequest<FileExclusionDTO> {
        APIRequest(
            path: "api/convos/\(conversationID.rawValue)/files/exclusion",
            pathComponents: ["api", "convos", conversationID.rawValue, "files", "exclusion"]
        )
    }

    /// Answers the stored list. 409 when too many files are already left out,
    /// 404 when the conversation is not the caller's.
    public static func set(
        conversationID: ConversationID,
        fileIDs: [String],
        excluded: Bool
    ) throws -> APIRequest<FileExclusionDTO> {
        try APIRequest(
            method: .post,
            path: "api/convos/\(conversationID.rawValue)/files/exclusion",
            pathComponents: ["api", "convos", conversationID.rawValue, "files", "exclusion"],
            body: FileExclusionChangeDTO(fileIds: fileIDs, excluded: excluded),
            // Setting a flag to a given value is idempotent.
            retryPolicy: .idempotent(maximumAttempts: 2)
        )
    }
}

struct FileExclusionChangeDTO: Encodable, Sendable {
    let fileIds: [String]
    let excluded: Bool
}

public struct FileExclusionDTO: Decodable, Equatable, Sendable {
    public let excludedFiles: [String]
}

/// One file a conversation carries, described the way the web's chat Files
/// panel does.
public struct ChatFileRow: Equatable, Identifiable, Sendable {
    public enum Delivery: Equatable, Sendable {
        /// Sent to the model as the file itself.
        case file
        /// Read as text.
        case text
        /// Not sent directly: reached through search or the code environment.
        case viaTools
    }

    public let id: String
    public var name: String
    public var mimeType: String?
    public var bytes: Int64?
    public var delivery: Delivery
    /// Indexed for file search.
    public var search: Bool
    /// Placed in the code environment.
    public var code: Bool
    /// Produced in the conversation rather than attached to it.
    public var made: Bool

    public var isImage: Bool { mimeType?.hasPrefix("image/") == true }

    /// Every file the messages carry, newest first, each listed once.
    public static func collect(_ messages: [ChatMessage]) -> [ChatFileRow] {
        var rows: [ChatFileRow] = []
        var listed: [String: Int] = [:]
        for message in messages.reversed() {
            for row in fileRows(of: message) {
                if let at = listed[row.id] {
                    // An earlier message stored the file itself, where a later one only pointed at it.
                    if rows[at].name.isEmpty, !row.name.isEmpty { rows[at] = row }
                } else {
                    listed[row.id] = rows.count
                    rows.append(row)
                }
            }
        }
        return rows
    }

    private static let codeContexts: Set<String> = ["execute_code", "execute_code_snapshot"]

    private static func fileRows(of message: ChatMessage) -> [ChatFileRow] {
        message.content.compactMap { part in
            switch part {
            case let .file(file):
                guard !file.id.isEmpty else { return nil }
                let code = file.context.map(codeContexts.contains) ?? false
                let search = file.embedded == true
                return ChatFileRow(
                    id: file.id,
                    name: file.filename,
                    mimeType: file.mimeType,
                    bytes: file.bytes.flatMap { $0 > 0 ? $0 : nil },
                    delivery: file.source == "text" ? .text : (code || search ? .viaTools : .file),
                    search: search,
                    code: code,
                    made: code
                )
            case let .generatedFile(file):
                guard let id = file.fileID, !id.isEmpty else { return nil }
                return ChatFileRow(
                    id: id,
                    name: file.filename,
                    mimeType: file.mimeType,
                    bytes: file.bytes.flatMap { $0 > 0 ? $0 : nil },
                    delivery: .viaTools,
                    search: false,
                    code: false,
                    made: true
                )
            default:
                return nil
            }
        }
    }
}
