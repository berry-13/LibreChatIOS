import Foundation
import LibreChatDomain
import LibreChatProtocol

extension LibreChatRepository {
    /// The deployment's trace viewer settings.
    func traceViewerSettings() -> TraceViewerSettings {
        LibreChatTracesAPI.settings(from: startupConfiguration)
    }

    /// Whether the conversation has a readable trace, as the web's
    /// `useConversationTraceAvailability` reads it: while the backend cannot
    /// decide yet, ask again after its delay, a bounded number of times.
    func traceAvailable(conversationID: ConversationID) async -> Bool {
        guard traceViewerSettings().enabled,
              LibreChatTracesAPI.isPersisted(conversationID.rawValue),
              (try? activeAccountID()) != nil else { return false }
        for _ in 0..<LibreChatTracesAPI.maxAvailabilityRetries {
            guard let result = try? await runtime.restClient.send(
                LibreChatTracesAPI.availability(conversationID: conversationID.rawValue)
            ) else { return false }
            guard !result.available, let delay = result.retryAfterMs, delay > 0 else { return result.available }
            try? await Task.sleep(for: .milliseconds(Int(min(delay, 60_000))))
            if Task.isCancelled { return false }
        }
        return false
    }

    func tracePage(conversationID: ConversationID, cursor: String?) async throws -> TracePage {
        _ = try activeAccountID()
        return try await runtime.restClient.send(
            LibreChatTracesAPI.records(conversationID: conversationID.rawValue, cursor: cursor)
        )
    }

    func traceRecord(
        conversationID: ConversationID,
        recordID: String,
        messageID: String,
        sourceID: String?
    ) async throws -> TraceRecordDetail {
        _ = try activeAccountID()
        return try await runtime.restClient.send(LibreChatTracesAPI.record(
            conversationID: conversationID.rawValue,
            recordID: recordID,
            messageID: messageID,
            sourceID: sourceID
        ))
    }
}
