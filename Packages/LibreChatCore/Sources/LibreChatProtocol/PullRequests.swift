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

    /// The batch route's version this client speaks; a server advertising
    /// another (or none, mid-upgrade) is not sent batches.
    public static let batchVersion = 1
    /// The most conversations one batch may name.
    public static let batchMax = 50
    /// A row's answer is fresh this long.
    public static let rowStaleAfter: Duration = .seconds(60)

    /// The web's sidebar gate: the batch route is newer than the flag, and a
    /// row from a replica that predates the code decision keeps asking.
    public static func shouldLookUpRow(startup: StartupConfigDTO?, conversation: Conversation) -> Bool {
        startup?.pullRequestsEnabled == true
            && startup?.pullRequestsBatchVersion == batchVersion
            && conversation.isCodeConversation != false
            && !["", "new", "PENDING"].contains(conversation.id.rawValue)
    }

    public static func batch(conversationIDs: [String]) throws -> APIRequest<ConversationPullRequestBatch> {
        try APIRequest(
            path: "api/convos/pull-requests",
            pathComponents: ["api", "convos", "pull-requests"],
            body: ["conversationIds": Array(conversationIDs.prefix(batchMax))]
        )
    }

    /// Whether a connection can be known at all: on any deployment with pull
    /// requests on, so a grant made before the app was turned off is found.
    public static func isConnectionKnowable(startup: StartupConfigDTO?) -> Bool {
        startup?.pullRequestsEnabled == true || startup?.pullRequestsConnect != nil
    }

    public static func advertisedProvider(startup: StartupConfigDTO?) -> PullRequestProvider? {
        startup?.pullRequestsConnect.flatMap(PullRequestProvider.init(rawValue:))
    }

    public static func connection() -> APIRequest<PullRequestConnection> {
        APIRequest(
            path: "api/pull-requests/oauth/status",
            pathComponents: ["api", "pull-requests", "oauth", "status"],
            retryPolicy: .never
        )
    }

    public static func disconnect() -> APIRequest<EmptyResponse> {
        APIRequest(
            method: .delete,
            path: "api/pull-requests/oauth",
            pathComponents: ["api", "pull-requests", "oauth"],
            retryPolicy: .never
        )
    }

    public static func conversation(id: String) -> APIRequest<ConversationPullRequestResponse> {
        APIRequest(
            path: "api/convos/\(id)/pull-request",
            pathComponents: ["api", "convos", id, "pull-request"],
            retryPolicy: .never
        )
    }
}
