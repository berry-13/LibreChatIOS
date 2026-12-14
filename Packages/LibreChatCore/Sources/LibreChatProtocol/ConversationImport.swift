import Foundation

/// `POST /api/convos/import`: one JSON export (LibreChat, ChatGPT,
/// Claude or the other formats the server recognizes) sent as the
/// multipart `file` field. The server answers 201 once every conversation
/// in it is saved.
public enum LibreChatConversationImportAPI {
    public static func importConversations(
        fileData: Data,
        filename: String,
        boundary: String = "LibreChatImport-\(UUID().uuidString)"
    ) throws -> APIRequest<EmptyResponse> {
        guard !fileData.isEmpty else {
            throw LibreChatProtocolError.unsupported("The file is empty.")
        }
        guard boundary.range(of: #"^[A-Za-z0-9._-]{1,128}$"#, options: .regularExpression) != nil else {
            throw LibreChatProtocolError.encoding("The multipart boundary is invalid.")
        }
        var body = Data()
        body.append(utf8: "--\(boundary)\r\n")
        body.append(utf8: 
            "Content-Disposition: form-data; name=\"file\"; filename=\"\(encodedFilename(filename))\"\r\n"
        )
        body.append(utf8: "Content-Type: application/json\r\n\r\n")
        body.append(fileData)
        body.append(utf8: "\r\n--\(boundary)--\r\n")
        // Typed as raw bytes so the multipart body is sent as is, not
        // encoded as JSON.
        let multipart: Data? = body
        return APIRequest(
            method: .post,
            path: "api/convos/import",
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
