import Foundation
import LibreChatDomain

/// `/api/convos/:id/pull-request`: the pull request a code conversation opened.
public enum LibreChatPullRequestsAPI {
    /// The web asks only when the deployment advertises the feature, for a
    /// saved conversation that ran against an attached code workspace.
    public static func shouldLookUp(startup: StartupConfigDTO?, conversation: Conversation) -> Bool {
        startup?.pullRequestsEnabled == true
            && conversation.isCodeConversation == true
            && !["", "new", "PENDING"].contains(conversation.id.rawValue)
    }

    public static func conversation(id: String) -> APIRequest<ConversationPullRequestResponse> {
        APIRequest(
            path: "api/convos/\(id)/pull-request",
            pathComponents: ["api", "convos", id, "pull-request"],
            retryPolicy: .never
        )
    }
}
