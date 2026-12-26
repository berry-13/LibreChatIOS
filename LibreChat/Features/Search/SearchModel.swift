import Foundation
import LibreChatDomain
import LibreChatProtocol
import Observation

/// One message that was found, with the piece of text around the words.
struct MessageHit: Identifiable, Equatable, Sendable {
    let id: MessageID
    let conversationID: ConversationID
    let title: String
    /// Nil for the person's own messages.
    let speaker: String?
    let excerpt: String
    let date: Date?
    let endpoint: String?
    let model: String?

    init(_ result: MessageSearchResult, words: SearchWords) {
        id = result.message.id
        conversationID = result.message.conversationID
        title = result.conversationTitle
        speaker = result.message.author == .user ? nil : result.message.author.displayName
        excerpt = words.excerpt(of: result.message.plainText)
        date = result.message.createdAt
        endpoint = result.endpoint
        model = result.model
    }

    /// What is known of a chat that only turned up through this message.
    var conversation: LibreChatDomain.Conversation {
        LibreChatDomain.Conversation(
            id: conversationID,
            title: title,
            model: model,
            updatedAt: date,
            target: endpoint.map { ConversationTarget(endpoint: $0, model: model) }
        )
    }
}

/// One chat that was found: by its title, or by the message shown with it.
struct ChatHit: Identifiable, Equatable, Sendable {
    let conversation: LibreChatDomain.Conversation
    let message: MessageHit?

    var id: ConversationID { conversation.id }
}

@MainActor
@Observable
final class SearchModel {
    enum Scope: String, CaseIterable, Identifiable {
        case conversations = "Chats"
        case messages = "Messages"

        var id: Self { self }
    }

    enum State: Equatable {
        case idle
        case searching
        case loaded
    }

    /// Why only what is saved on this device could be searched.
    enum Problem: Equatable {
        case noConnection
        case serverFailed
    }

    private let repository: any ConversationRepository
    private let isOffline: @MainActor () -> Bool
    private let onUnauthorized: @MainActor () async -> Void
    private let listedConversations: @MainActor () -> [LibreChatDomain.Conversation]
    private let debounce: @Sendable () async throws -> Void
    private var searchTask: Task<Void, Never>?
    private var savedTask: Task<Void, Never>?
    private var requestGeneration: UInt64 = 0
    private var searchedQuery = ""
    /// Chats saved on this device, read once for each visit to the search.
    private var saved: [LibreChatDomain.Conversation] = []
    private var serverConversations: [LibreChatDomain.Conversation] = []
    /// The server named every chat it knows for these words.
    private var serverIsComplete = false

    var query = ""
    var scope: Scope = .conversations
    private(set) var state: State = .idle
    private(set) var problem: Problem?
    /// The words the rows are for.
    private(set) var words = SearchWords()
    private(set) var chats: [ChatHit] = []
    private(set) var messages: [MessageHit] = []
    private(set) var nextConversationCursor: String?
    private(set) var isLoadingMore = false
    private(set) var paginationError: String?

    init(
        repository: any ConversationRepository,
        isOffline: @escaping @MainActor () -> Bool,
        onUnauthorized: @escaping @MainActor () async -> Void,
        listedConversations: @escaping @MainActor () -> [LibreChatDomain.Conversation] = { [] },
        debounce: @escaping @Sendable () async throws -> Void = {
            try await Task.sleep(for: .milliseconds(200))
        }
    ) {
        self.repository = repository
        self.isOffline = isOffline
        self.onUnauthorized = onUnauthorized
        self.listedConversations = listedConversations
        self.debounce = debounce
    }

    var normalizedQuery: String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var isActive: Bool { !normalizedQuery.isEmpty }

    /// What is already here answers at once; the server adds to it.
    func queryChanged() {
        #if DEBUG
        PreviewSearchMeter.shared.typed(query) { [weak self] in
            var rows = PreviewSearchMeter.Rows()
            guard let self else { return rows }
            rows.isDone = state == .loaded
            rows.usable = chats.count
            return rows
        }
        #endif
        guard isActive else { return clear() }
        // Only a space was added or taken away.
        guard normalizedQuery != searchedQuery else { return }
        searchedQuery = normalizedQuery
        words = SearchWords(query)
        loadSaved()
        messages.removeAll { !words.matches($0.excerpt) }
        let found = Set(messages.map(\.conversationID))
        serverConversations.removeAll { !words.matches($0.title) && !found.contains($0.id) }
        start(waits: true)
    }

    func retry() {
        guard isActive else { return }
        start(waits: false)
    }

    private func clear() {
        searchTask?.cancel()
        savedTask?.cancel()
        savedTask = nil
        requestGeneration &+= 1
        state = .idle
        problem = nil
        words = SearchWords()
        searchedQuery = ""
        saved = []
        serverConversations = []
        serverIsComplete = false
        chats = []
        messages = []
        nextConversationCursor = nil
        paginationError = nil
    }

    private func start(waits: Bool) {
        searchTask?.cancel()
        requestGeneration &+= 1
        serverIsComplete = false
        nextConversationCursor = nil
        paginationError = nil
        state = .searching
        arrange()
        let query = normalizedQuery
        let words = words
        let generation = requestGeneration
        let needsDebounce = waits && !isOffline()
        searchTask = Task { [weak self, debounce] in
            // A newer query cancels this one while it waits.
            if needsDebounce { do { try await debounce() } catch { return } }
            guard !Task.isCancelled else { return }
            await self?.search(query, words: words, generation: generation)
        }
    }

    private func loadSaved() {
        guard savedTask == nil else { return }
        savedTask = Task { [weak self, repository] in
            let page = try? await repository.cachedConversations(limit: 500)
            guard let self, !Task.isCancelled, let page else { return }
            saved = page.conversations.filter { !$0.isTemporaryConversation }
            arrange()
        }
    }

    private enum Answer: Sendable {
        case chats(Result<ConversationPage, any Error>)
        case messages(Result<[MessageHit], any Error>)
    }

    private func search(_ query: String, words: SearchWords, generation: UInt64) async {
        if isOffline() {
            await searchSavedMessages(words, generation: generation)
            guard generation == requestGeneration else { return }
            finish(.noConnection)
            return
        }

        var failure: (any Error)?
        await withTaskGroup(of: Answer.self) { group in
            group.addTask { [repository] in
                do {
                    return .chats(.success(try await repository.searchConversations(query: query, cursor: nil, limit: 25)))
                } catch { return .chats(.failure(error)) }
            }
            group.addTask { [repository] in
                do {
                    let page = try await repository.searchMessages(query: query)
                    return .messages(.success(page.results.map { MessageHit($0, words: words) }))
                } catch { return .messages(.failure(error)) }
            }
            for await answer in group {
                guard generation == requestGeneration else { return group.cancelAll() }
                switch answer {
                case let .chats(.success(page)):
                    serverConversations = page.conversations
                    nextConversationCursor = page.nextCursor
                    serverIsComplete = page.nextCursor == nil
                    arrange()
                case let .messages(.success(hits)):
                    messages = hits
                    arrange()
                case let .chats(.failure(error)), let .messages(.failure(error)):
                    if failure == nil || error.isUnauthorized { failure = error }
                }
            }
        }
        guard generation == requestGeneration, !Task.isCancelled else { return }
        guard let failure else { return finish(nil) }
        if failure.isUnauthorized {
            await onUnauthorized()
            guard generation == requestGeneration else { return }
        }
        await searchSavedMessages(words, generation: generation)
        guard generation == requestGeneration else { return }
        if case .transport? = failure as? LibreChatProtocolError {
            finish(.noConnection)
        } else {
            finish(.serverFailed)
        }
    }

    private func finish(_ problem: Problem?) {
        self.problem = problem
        state = .loaded
        arrange()
    }

    private func searchSavedMessages(_ words: SearchWords, generation: UInt64) async {
        let task = Task.detached { [repository] in
            try await repository.searchSavedMessages(words).map { MessageHit($0, words: words) }
        }
        let hits = await withTaskCancellationHandler { try? await task.value } onCancel: { task.cancel() }
        guard generation == requestGeneration, let hits else { return }
        let known = Set(messages.map(\.id))
        messages += hits.filter { !known.contains($0.id) }
    }

    func loadMoreIfNeeded(after hit: ChatHit) async {
        guard state == .loaded, hit.id == chats.last?.id, let nextConversationCursor,
              !isLoadingMore, !isOffline() else { return }
        await loadMore(cursor: nextConversationCursor)
    }

    func loadMoreAgain() async {
        guard let nextConversationCursor, !isLoadingMore else { return }
        await loadMore(cursor: nextConversationCursor)
    }

    private func loadMore(cursor first: String) async {
        let generation = requestGeneration
        isLoadingMore = true
        paginationError = nil
        defer { isLoadingMore = false }
        do {
            var cursor: String? = first
            // Only a new last row asks for more, so go on until there is one.
            while let current = cursor {
                let page = try await repository.searchConversations(query: normalizedQuery, cursor: current, limit: 25)
                guard generation == requestGeneration else { return }
                nextConversationCursor = page.nextCursor == current ? nil : page.nextCursor
                serverConversations += page.conversations
                // Below what is on screen, so nothing moves under a finger.
                let known = Set(chats.map(\.id))
                let new = page.conversations.filter { !known.contains($0.id) }.map { conversation in
                    ChatHit(
                        conversation: conversation,
                        message: words.matches(conversation.title)
                            ? nil : messages.first { $0.conversationID == conversation.id }
                    )
                }
                chats += new
                cursor = new.isEmpty ? nextConversationCursor : nil
                if page.nextCursor == nil { dropUnknownChats() }
            }
        } catch {
            // The failure of an older search says nothing about this one.
            guard generation == requestGeneration, !(error is CancellationError) else { return }
            if error.isUnauthorized { await onUnauthorized() }
            guard generation == requestGeneration else { return }
            paginationError = error.userFacingMessage
        }
    }

    /// The server has named every chat now. One that is only saved here was
    /// deleted or renamed elsewhere.
    private func dropUnknownChats() {
        serverIsComplete = true
        let known = Set(serverConversations.map(\.id))
            .union(listedConversations().map(\.id))
            .union(messages.map(\.conversationID))
        chats.removeAll { !known.contains($0.id) }
    }

    /// Chats with the words in their title come first, then those where only
    /// the text has them, the newest on top in both.
    private func arrange() {
        var known: [ConversationID: LibreChatDomain.Conversation] = [:]
        var order: [LibreChatDomain.Conversation] = []
        func add(_ conversation: LibreChatDomain.Conversation) {
            guard !conversation.id.isLocalDraft, known[conversation.id] == nil else { return }
            known[conversation.id] = conversation
            order.append(conversation)
        }
        serverConversations.forEach(add)
        let found = Set(messages.map(\.conversationID))
        // Without the server the name of the model is worth a try as well.
        let searchesModels = isOffline() || problem != nil
        func isFound(_ conversation: LibreChatDomain.Conversation) -> Bool {
            words.matches(conversation.title) || (searchesModels && words.matches(conversation.model ?? ""))
        }
        for conversation in listedConversations()
        where found.contains(conversation.id) || isFound(conversation) { add(conversation) }
        // A chat deleted elsewhere stays saved here until the list is complete.
        for conversation in saved
        where found.contains(conversation.id) || (!serverIsComplete && isFound(conversation)) { add(conversation) }
        messages.map(\.conversation).forEach(add)

        let sorted = order.enumerated().sorted { first, second in
            let (left, right) = (first.element.updatedAt ?? .distantPast, second.element.updatedAt ?? .distantPast)
            return left == right ? first.offset < second.offset : left > right
        }.map(\.element)
        let first = Dictionary(messages.map { ($0.conversationID, $0) }) { first, _ in first }
        let hits = sorted.map { conversation in
            ChatHit(
                conversation: conversation,
                message: words.matches(conversation.title) ? nil : first[conversation.id]
            )
        }
        chats = hits.filter { words.matches($0.conversation.title) } + hits.filter { !words.matches($0.conversation.title) }
    }
}
