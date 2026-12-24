import Foundation
import LibreChatDomain
import Testing
@testable import LibreChatProtocol

struct ServerErrorCopyTests {
    @Test func typedPayloadsReadAsSentencesAndProseIsKept() {
        #expect(ServerErrorCopy.text(#"{"type":"tool_call_truncated"}"#).hasPrefix("The model reached"))
        #expect(ServerErrorCopy.text(#"Failed: {"type":"concurrent","limit":3}"#).contains("3 messages"))
        #expect(ServerErrorCopy.text(#"{"error":{"code":"invalid_api_key"}}"#) == "The API key in use was rejected.")
        for kept in ["Provider is down", #"{"type":"new_code_from_a_newer_server"}"#] {
            #expect(ServerErrorCopy.text(kept) == kept)
        }
    }

    @Test func persistedFailuresAndFilteredRepliesAreMarked() throws {
        func message(_ json: String) throws -> ChatMessage {
            try JSONDecoder().decode(LibreChatMessageDTO.self, from: Data(json.utf8)).domainModel()
        }
        let failed = try message(#"""
        {"messageId":"a","conversationId":"c","isCreatedByUser":false,"error":true,
         "text":"{\"type\":\"refusal\"}","finish_reason":"refusal"}
        """#)
        guard case let .error(error) = failed.content.first else {
            Issue.record("Expected an error part")
            return
        }
        #expect(error.code == "refusal")
        #expect(!failed.wasStoppedByContentFilter)

        let filtered = try message(#"""
        {"messageId":"b","conversationId":"c","isCreatedByUser":false,
         "text":"Partial","finish_reason":"content_filter"}
        """#)
        #expect(filtered.wasStoppedByContentFilter)
    }
}
