import Foundation
import LibreChatDomain
import LibreChatProtocol

struct ToolApprovalResolutionPayload: Encodable, Sendable {
    let toolCallID: String
    let decision: String
    let editedArguments: [String: JSONValue]?
    let responseText: String?
    let reason: String?
    let scope: String

    private enum CodingKeys: String, CodingKey {
        case toolCallID = "tool_call_id"
        case decision, editedArguments, responseText, reason, scope
    }
}
