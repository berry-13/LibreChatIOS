import LibreChatDomain
import LibreChatProtocol
import XCTest
@testable import LibreChat

actor ConversationListRepositoryDouble: ConversationListFeatureRepository {
    enum DuplicateOutcome: Sendable {
        case success(ConversationDuplicationResult)
        case failure(ConversationDuplicationError)
    }

    struct RememberedTargetSelection: Equatable {
        let optionID: String
        let profileID: ServerProfileID
        let accountID: AccountID
    }

    private var pages: [ConversationPage]
    private var cachedPage: ConversationPage?
    private var catalogs: [TargetCatalogSnapshot]
    private var duplicateOutcomes: [DuplicateOutcome]
    private var duplicateRequests = 0
    private var rememberedTargets: [RememberedTargetSelection] = []
    /// The pins on the server; nil when it does not answer.
    private var serverFavorites: [ChatFavorite]?
    private(set) var savedFavorites: [[ChatFavorite]] = []
    /// Runs after a list was read and before its answer arrives.
    private var beforeListAnswer: (@Sendable () async throws -> Void)?
    /// Runs before the cached conversation page resolves.
    private var beforeCacheAnswer: (@Sendable () async -> Void)?

    init(
        pages: [ConversationPage],
        cachedPage: ConversationPage? = nil,
        catalogs: [TargetCatalogSnapshot] = [],
        duplicateOutcomes: [DuplicateOutcome] = [],
        serverFavorites: [ChatFavorite]? = []
    ) {
        self.serverFavorites = serverFavorites
        self.pages = pages
        self.cachedPage = cachedPage
        self.catalogs = catalogs
        self.duplicateOutcomes = duplicateOutcomes
    }

    func whileCacheIsOnItsWay(_ action: @escaping @Sendable () async -> Void) { beforeCacheAnswer = action }

    func cachedConversations(limit: Int) async -> ConversationPage? {
        let action = beforeCacheAnswer
        beforeCacheAnswer = nil
        await action?()
        return cachedPage
    }

    func whileAListIsOnItsWay(_ action: @escaping @Sendable () async throws -> Void) { beforeListAnswer = action }

    func conversations(cursor: String?, limit: Int) async throws -> ConversationPage {
        guard !pages.isEmpty else { return ConversationPage(conversations: []) }
        let page = pages.removeFirst()
        let action = beforeListAnswer
        beforeListAnswer = nil
        try await action?()
        return page
    }
    func archivedConversations(cursor: String?, limit: Int) -> ConversationPage {
        ConversationPage(conversations: [])
    }

    func conversation(id: ConversationID) throws -> Conversation {
        throw LibreChatProtocolError.unsupported("Not used by this test.")
    }

    func cachedMessages(conversationID: ConversationID) -> [ChatMessage] { [] }
    func messages(conversationID: ConversationID) -> [ChatMessage] { [] }
    func searchConversations(query: String, cursor: String?, limit: Int) -> ConversationPage {
        ConversationPage(conversations: [])
    }
    func searchMessages(query: String) -> MessageSearchPage { MessageSearchPage(results: []) }
    func availableChatTargets() -> [ChatTargetOption] { [] }
    func targetCatalog(recentOptionID: String?) -> TargetCatalogSnapshot {
        guard !catalogs.isEmpty else {
            return TargetCatalogSnapshot(
                profileID: ServerProfileID(rawValue: "profile"),
                accountID: AccountID(rawValue: "account"),
                fetchedAt: Date(timeIntervalSince1970: 0),
                options: [],
                agentDiscoveryStatus: .notSupported
            )
        }
        return catalogs.removeFirst()
    }
    func newChatTargetCatalog() -> TargetCatalogSnapshot {
        targetCatalog(recentOptionID: nil)
    }
    func rememberRecentChatTargetOptionID(
        _ optionID: String,
        profileID: ServerProfileID,
        accountID: AccountID
    ) {
        rememberedTargets.append(.init(
            optionID: optionID,
            profileID: profileID,
            accountID: accountID
        ))
    }
    func rememberedTargetSelections() -> [RememberedTargetSelection] { rememberedTargets }
    func createConversation(title: String, target: ConversationTarget) -> Conversation {
        Conversation(id: ConversationID(localDraftID: UUID()), title: title, target: target)
    }
    func delete(id: ConversationID) {}
    func rename(id: ConversationID, title: String) throws -> Conversation {
        throw LibreChatProtocolError.unsupported("Not used by this test.")
    }
    func archive(id: ConversationID, isArchived: Bool) throws -> Conversation {
        throw LibreChatProtocolError.unsupported("Not used by this test.")
    }
    func pin(id: ConversationID, pinned: Bool) throws -> Conversation {
        throw LibreChatProtocolError.unsupported("Not used by this test.")
    }
    func duplicate(
        _ request: ConversationDuplicationRequest
    ) throws -> ConversationDuplicationResult {
        duplicateRequests += 1
        guard !duplicateOutcomes.isEmpty else {
            throw ConversationDuplicationError.preflightReadFailed
        }
        switch duplicateOutcomes.removeFirst() {
        case let .success(result): return result
        case let .failure(error): throw error
        }
    }
    func duplicateRequestCount() -> Int { duplicateRequests }
    func chatFavorites() throws -> [ChatFavorite] {
        guard let serverFavorites else { throw LibreChatProtocolError.invalidResponse }
        return serverFavorites
    }
    func replaceChatFavorites(_ favorites: [ChatFavorite]) -> [ChatFavorite] {
        savedFavorites.append(favorites)
        serverFavorites = favorites
        return favorites
    }
}
