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
}
