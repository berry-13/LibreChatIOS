import Foundation
import LibreChatDomain

/// A conversation's workspace decision: the protocols the deployment
/// advertises and `PATCH /api/code-environments/conversations/:id/decision`.
public enum LibreChatCodeWorkspaceAPI {
    public static func protocolSupport(from startup: StartupConfigDTO?) -> CodeWorkspaceProtocol {
        CodeWorkspaceProtocol(
            decisionVersion: startup?.codeEnvironmentDecisionVersion,
            moveVersion: startup?.codeEnvironmentMoveVersion,
            transitionVersion: startup?.codeEnvironmentTransitionVersion,
            recoveryVersion: startup?.codeWorkspaceRecoveryVersion,
            inheritanceVersion: startup?.codeWorkspaceInheritanceVersion
        )
    }

    /// The decision after an explicit move, attach or detach.
    public struct DecisionResponse: Codable, Hashable, Sendable {
        public var conversationId: String
        public var codeEnvironmentMode: CodeEnvironmentMode
        /// Absent once the chat continues without an attached machine.
        public var codeWorkspaces: [CodeWorkspaceSelection]?
    }

    private struct DecisionBody: Encodable, Sendable {
        var from: [CodeWorkspaceSelection]
        var to: [CodeWorkspaceSelection]
    }

    /// Replaces the sealed decision whole. `from` repeats the stored
    /// selections so a stale client cannot replace one it has not seen; an
    /// empty `to` continues without an attached machine.
    public static func replaceDecision(conversationID: String, from: [CodeWorkspaceSelection], to: [CodeWorkspaceSelection]) throws -> APIRequest<DecisionResponse> {
        try APIRequest(
            method: .patch,
            path: "api/code-environments/conversations/\(conversationID)/decision",
            pathComponents: ["api", "code-environments", "conversations", conversationID, "decision"],
            body: DecisionBody(from: from, to: to)
        )
    }
}
