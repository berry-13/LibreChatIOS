import Foundation
import LibreChatDomain
import LibreChatProtocol

extension LibreChatRepository {
    func pullRequestLookupEnabled(for conversation: LibreChatDomain.Conversation) -> Bool {
        LibreChatPullRequestsAPI.shouldLookUp(startup: startupConfiguration, conversation: conversation)
    }

    /// The conversation's pull request, nil when it has none.
    func conversationPullRequest(conversationID: ConversationID) async throws -> ConversationPullRequest? {
        _ = try activeAccountID()
        return try await runtime.restClient.send(
            LibreChatPullRequestsAPI.conversation(id: conversationID.rawValue)
        ).pullRequest
    }

    /// Nil when this deployment cannot know a connection, so nothing is asked.
    func pullRequestConnection() async throws -> PullRequestConnection? {
        _ = try activeAccountID()
        guard LibreChatPullRequestsAPI.isConnectionKnowable(startup: startupConfiguration) else { return nil }
        return try await runtime.restClient.send(LibreChatPullRequestsAPI.connection())
    }

    func advertisedPullRequestProvider() -> PullRequestProvider? {
        LibreChatPullRequestsAPI.advertisedProvider(startup: startupConfiguration)
    }

    func disconnectPullRequestAccount() async throws {
        _ = try activeAccountID()
        _ = try await runtime.restClient.send(LibreChatPullRequestsAPI.disconnect())
    }
}

extension LibreChatRepository {
    func pullRequestRowLookupEnabled(for conversation: LibreChatDomain.Conversation) -> Bool {
        LibreChatPullRequestsAPI.shouldLookUpRow(startup: startupConfiguration, conversation: conversation)
    }

    /// Pull requests for up to 50 sidebar rows in one request.
    func conversationPullRequests(conversationIDs: [ConversationID]) async throws -> ConversationPullRequestBatch {
        _ = try activeAccountID()
        return try await runtime.restClient.send(
            LibreChatPullRequestsAPI.batch(conversationIDs: conversationIDs.map(\.rawValue))
        )
    }
}
