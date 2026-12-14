import Foundation
import LibreChatDomain

/// `/api/traces/:conversationId`: availability, the record pages and one
/// record's detail.
public enum LibreChatTracesAPI {
    /// The web asks again on `retryAfterMs` at most this many times.
    public static let maxAvailabilityRetries = 10
    public static let cursorMaxLength = 4096
    public static let sourceIDMaxLength = 128
    public static let recordIDMaxLength = 256

    /// The web's `resolveTraceViewerConfig`: everything is off unless the
    /// deployment turned it on explicitly.
    public static func settings(from startup: StartupConfigDTO?) -> TraceViewerSettings {
        let config = startup?.interface?.objectValue?["traceViewer"]?.objectValue
        return TraceViewerSettings(
            enabled: config?["enabled"] == .bool(true),
            showInputOutput: config?["showInputOutput"] == .bool(true),
            showToolNames: config?["showToolNames"] == .bool(true)
        )
    }

    /// A conversation the server has persisted: the web never asks for a
    /// new, pending or search conversation.
    public static func isPersisted(_ conversationID: String) -> Bool {
        !conversationID.isEmpty && !["new", "PENDING", "search"].contains(conversationID)
    }

    public static func availability(conversationID: String) -> APIRequest<TraceAvailability> {
        APIRequest(
            path: "api/traces/\(conversationID)/availability",
            pathComponents: ["api", "traces", conversationID, "availability"]
        )
    }

    public static func records(conversationID: String, cursor: String? = nil) -> APIRequest<TracePage> {
        APIRequest(
            path: "api/traces/\(conversationID)/records",
            pathComponents: ["api", "traces", conversationID, "records"],
            queryItems: cursor.map { [URLQueryItem(name: "cursor", value: $0)] } ?? [],
            retryPolicy: .never
        )
    }

    /// `messageID` is the turn the list attributed the record to, and
    /// `sourceID` the page that listed it, so the detail reads the same project.
    public static func record(
        conversationID: String,
        recordID: String,
        messageID: String,
        sourceID: String?
    ) -> APIRequest<TraceRecordDetail> {
        var items = [URLQueryItem(name: "message", value: messageID)]
        if let sourceID { items.append(URLQueryItem(name: "source", value: sourceID)) }
        return APIRequest(
            path: "api/traces/\(conversationID)/records/\(recordID)",
            pathComponents: ["api", "traces", conversationID, "records", recordID],
            queryItems: items,
            retryPolicy: .never
        )
    }
}
