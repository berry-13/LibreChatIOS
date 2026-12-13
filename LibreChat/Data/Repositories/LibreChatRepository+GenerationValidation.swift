import Foundation
import LibreChatDomain
import LibreChatProtocol
import OSLog

extension LibreChatRepository {
    static func isClientLocalMessageID(_ messageID: MessageID) -> Bool {
        messageID.rawValue.hasPrefix("local-")
    }

    func registerTemporaryConversation(_ conversationID: ConversationID) async {
        guard temporaryConversationIDs.insert(conversationID).inserted,
              let accountID else { return }
        do {
            try await cache.purgeTemporaryConversationContent(
                profileID: profile.id,
                accountID: accountID,
                conversationID: conversationID
            )
        } catch {
            AppLog.persistence.error("Temporary Chat local cache purge failed.")
        }
    }

    func rejectTemporaryDurableQueue(_ conversationID: ConversationID) throws {
        guard !temporaryConversationIDs.contains(conversationID) else {
            throw LibreChatProtocolError.unsupported(
                "Temporary Chat follow-ups stay in the live composer and are not written to the durable queue."
            )
        }
    }

    /// Generation creates a persisted user message, so a caller-provided
    /// coordinate must remain safe across JSON, cache, and URL/path handling.
    /// LibreChat normally uses UUIDs, while compatible deployments and test
    /// fixtures also use opaque URL-safe identifiers; accept that common
    /// persisted subset rather than silently rewriting the caller's retry ID.
    static func isSafeGenerationMessageID(_ messageID: MessageID) -> Bool {
        let value = messageID.rawValue
        guard (1...128).contains(value.utf8.count),
              value.unicodeScalars.allSatisfy({ scalar in
                  switch scalar.value {
                  case 48...57, 65...90, 97...122, 45, 46, 95, 126:
                      true // ASCII alphanumeric, '-', '.', '_', '~'
                  default:
                      false
                  }
              }) else {
            return false
        }
        switch value.uppercased() {
        case "NEW", "NO_PARENT", "00000000-0000-0000-0000-000000000000":
            return false
        default:
            return !value.lowercased().hasPrefix("local-")
        }
    }

    static func isValidRecoverySteerIdentifier(_ value: String) -> Bool {
        guard (1...128).contains(value.utf8.count) else { return false }
        return value.unicodeScalars.allSatisfy { scalar in
            switch scalar.value {
            case 48...57, 65...90, 97...122, 45, 58, 95:
                true // ASCII alphanumeric, '-', ':', '_'
            default:
                false
            }
        }
    }

    static func preliminaryResponseMessageID(for target: MessageID) -> String {
        let normalized = String(target.rawValue.reversed().drop(while: { $0 == "_" }).reversed())
        return normalized + "_"
    }

    static func containsReservedPromptMarkup(_ text: String, messageID: MessageID) -> Bool {
        let artifactDocument = ArtifactParser.parse(messageID: messageID, text: text)
        guard artifactDocument.nextDocumentOrderIndex == 0 else { return true }

        let citationResolution = CitationMarkerResolver.resolve(
            text,
            sources: CitationSourceCatalog()
        )
        return citationResolution.cleanedText != text
            || citationResolution.discardedAnchorCount > 0
            || !citationResolution.citations.isEmpty
            || !citationResolution.highlights.isEmpty
    }

    static func isRootParentSentinel(_ messageID: MessageID) -> Bool {
        switch messageID.rawValue.uppercased() {
        case "00000000-0000-0000-0000-000000000000", "NO_PARENT": return true
        default: return false
        }
    }

    static func isFatalStreamError(_ error: LibreChatProtocolError) -> Bool {
        switch error {
        case .invalidResponse, .unauthorized, .generationConflict, .decoding,
             .encoding, .unsupported, .keychain, .responseTooLarge:
            true
        case let .httpStatus(status, _, _):
            (400..<500).contains(status) && status != 429
        case .serverNotReady, .transport:
            false
        }
    }

    static func logLabel(for state: GenerationState) -> String {
        switch state {
        case .completed: "completed"
        case .aborted: "aborted"
        case .failed: "failed"
        case .superseded: "superseded"
        case .starting: "starting"
        case .streaming: "streaming"
        case .awaitingApproval: "awaitingApproval"
        case .reconnecting: "reconnecting"
        case .reconciling: "reconciling"
        case .stopping: "stopping"
        }
    }
}
