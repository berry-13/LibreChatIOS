import LibreChatDomain
import LibreChatProtocol
import XCTest
@testable import LibreChat

actor SearchRepositoryDouble: ConversationRepository {
    private let cached: [Conversation]
    private let hits: [MessageSearchResult]
    private let savedHits: [MessageSearchResult]
    private let failure: LibreChatProtocolError?
    private var alphaCalls = 0

    init(
        cached: [Conversation] = [],
        hits: [MessageSearchResult] = [],
        savedHits: [MessageSearchResult] = [],
        failure: LibreChatProtocolError? = nil
    ) {
        self.cached = cached
        self.hits = hits
        self.savedHits = savedHits
        self.failure = failure
    }

    func searchSavedMessages(_ words: SearchWords) -> [MessageSearchResult] { savedHits }

    func cachedConversations(limit: Int) -> ConversationPage? {
        ConversationPage(conversations: Array(cached.prefix(limit)), isFromCache: true)
    }

    func conversations(cursor: String?, limit: Int) throws -> ConversationPage {
        ConversationPage(conversations: [])
    }

    func conversation(id: ConversationID) throws -> Conversation {
        throw LibreChatProtocolError.unsupported("Not used by this test.")
    }

    func cachedMessages(conversationID: ConversationID) throws -> [ChatMessage] { [] }
    func messages(conversationID: ConversationID) throws -> [ChatMessage] { [] }

    func searchConversations(
        query: String,
        cursor: String?,
        limit: Int
    ) async throws -> ConversationPage {
        if let failure { throw failure }
        if query == "alpha" {
            alphaCalls += 1
            let call = alphaCalls
            try? await Task.sleep(for: call == 1 ? .milliseconds(250) : .milliseconds(100))
            return ConversationPage(conversations: [Conversation(
                id: .init(rawValue: call == 1 ? "stale-alpha" : "fresh-alpha"),
                title: call == 1 ? "Stale alpha" : "Fresh alpha"
            )])
        }
        if query == "paged" {
            // The second page brings nothing new.
            let id = cursor == "3" ? "last" : "first"
            return ConversationPage(
                conversations: [Conversation(id: .init(rawValue: id), title: "Paged \(id)")],
                nextCursor: cursor == nil ? "2" : cursor == "2" ? "3" : nil
            )
        }
        try? await Task.sleep(for: .milliseconds(50))
        return ConversationPage(conversations: [Conversation(
            id: .init(rawValue: "beta"),
            title: "Beta"
        )])
    }

    func searchMessages(query: String) throws -> MessageSearchPage {
        if let failure { throw failure }
        return MessageSearchPage(results: hits)
    }

    func availableChatTargets() throws -> [ChatTargetOption] { [] }

    func createConversation(title: String, target: ConversationTarget) throws -> Conversation {
        throw LibreChatProtocolError.unsupported("Not used by this test.")
    }

    func delete(id: ConversationID) throws {}
}
