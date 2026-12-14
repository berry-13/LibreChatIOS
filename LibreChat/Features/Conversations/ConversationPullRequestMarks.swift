import Foundation
import LibreChatDomain
import LibreChatProtocol

/// The sidebar's pull request marks, as the web's row query loads them:
/// every row that may have one is asked in shared batches of up to 50, one
/// request at a time, never polled, and asked again only once its answer is
/// a minute old when the list or the app comes back.
@Observable
@MainActor
final class ConversationPullRequestMarks {
    private(set) var marks: [ConversationID: ConversationPullRequest] = [:]
    private var answeredAt: [ConversationID: ContinuousClock.Instant] = [:]
    private var owner: AccountID?

    func load(
        repository: LibreChatRepository?,
        account: AccountID?,
        conversations: [LibreChatDomain.Conversation],
        isActive: Bool
    ) async {
        if owner != account {
            // The marks belong to one account; a switch starts over.
            owner = account
            marks = [:]
            answeredAt = [:]
        }
        guard isActive, let repository, account != nil else { return }
        // Rows mounted together share one request.
        try? await Task.sleep(for: .milliseconds(30))
        let now = ContinuousClock.now
        var ids: [ConversationID] = []
        var seen = Set<ConversationID>()
        for conversation in conversations where seen.insert(conversation.id).inserted {
            guard await repository.pullRequestRowLookupEnabled(for: conversation) else { continue }
            if let answered = answeredAt[conversation.id], now - answered < LibreChatPullRequestsAPI.rowStaleAfter { continue }
            ids.append(conversation.id)
        }
        var start = 0
        while start < ids.count, !Task.isCancelled {
            let chunk = Array(ids[start..<min(start + LibreChatPullRequestsAPI.batchMax, ids.count)])
            start += chunk.count
            guard let batch = try? await repository.conversationPullRequests(conversationIDs: chunk),
                  owner == account else { return }
            let answered = ContinuousClock.now
            let byID = Dictionary(batch.results.map { ($0.conversationId, $0) }, uniquingKeysWith: { first, _ in first })
            for id in chunk {
                let entry = byID[id.rawValue]
                // A failed lookup leaves the row as it was.
                if entry?.error != nil { continue }
                marks[id] = entry?.pullRequest
                answeredAt[id] = answered
            }
        }
    }
}
