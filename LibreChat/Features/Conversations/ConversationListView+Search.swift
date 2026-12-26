import LibreChatDomain
import SwiftUI

extension ConversationListView {
    @ViewBuilder
    var searchResults: some View {
        if let problem = searchModel.problem {
            HStack(spacing: 12) {
                Label {
                    Text(problem == .noConnection
                        ? "No connection. You see what is saved on this device."
                        : "The server cannot search right now. You see what is saved on this device.")
                } icon: {
                    Image(systemName: problem == .noConnection ? "wifi.slash" : "exclamationmark.triangle")
                }
                .font(.footnote)
                .foregroundStyle(.secondary)
                Spacer(minLength: 0)
                Button("Try again") { searchModel.retry() }
                    .font(.footnote.weight(.semibold))
                    .buttonStyle(.bordered)
                    .disabled(searchModel.state == .searching)
                    .accessibilityIdentifier("search-try-again")
            }
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
        }

        switch searchModel.scope {
        case .conversations:
            ForEach(searchModel.chats) { hit in
                Button { open(hit) } label: {
                    SearchHitRow(
                        title: hit.conversation.title,
                        date: hit.conversation.updatedAt,
                        endpoint: hit.conversation.target?.endpoint,
                        model: hit.conversation.model,
                        option: sidebarIconOption(for: hit.conversation),
                        message: hit.message,
                        words: searchModel.words
                    )
                }
                .buttonStyle(.plain)
                .task(id: searchModel.state) { await searchModel.loadMoreIfNeeded(after: hit) }
                .accessibilityIdentifier("search-conversation-\(hit.id.rawValue)")
            }
        case .messages:
            ForEach(searchModel.messages) { message in
                Button { open(message) } label: {
                    SearchHitRow(
                        title: message.title,
                        date: message.date,
                        endpoint: message.endpoint,
                        model: message.model,
                        message: message,
                        words: searchModel.words
                    )
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("search-message-\(message.id.rawValue)")
            }
        }

        searchStatus
    }

    private var hasRows: Bool {
        searchModel.scope == .conversations ? !searchModel.chats.isEmpty : !searchModel.messages.isEmpty
    }

    /// Below the rows, so they never move when it comes and goes.
    @ViewBuilder
    private var searchStatus: some View {
        if searchModel.state == .searching || searchModel.isLoadingMore {
            HStack(spacing: 10) {
                if hasRows { Spacer() }
                ProgressView()
                if hasRows { Spacer() } else { Text("Searching…").foregroundStyle(.secondary) }
            }
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
            .accessibilityElement(children: .combine)
            .accessibilityLabel("Searching")
        } else if !hasRows {
            nothingFound
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
        } else if searchModel.scope == .conversations, let message = searchModel.paginationError {
            HStack(spacing: 12) {
                Text(message)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                Spacer(minLength: 0)
                Button("Try again") { Task { await searchModel.loadMoreAgain() } }
                    .font(.footnote.weight(.semibold))
                    .buttonStyle(.bordered)
            }
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
        }
    }

    private var nothingFound: some View {
        let isWholeSearch = searchModel.problem == nil
        let showsChats = searchModel.scope == .messages && !searchModel.chats.isEmpty
        return ContentUnavailableView {
            Label(
                searchModel.scope == .messages ? "No messages found" : "No chats found",
                systemImage: "magnifyingglass"
            )
        } description: {
            if showsChats {
                Text("The words are only in the title of a chat.")
            } else if isWholeSearch {
                Text("Try fewer or other words.")
            } else {
                Text("Only chats you opened on this device before can be searched right now.")
            }
        } actions: {
            if showsChats {
                Button("Show chats") { searchModel.scope = .conversations }
                    .buttonStyle(.main)
            } else {
                Button("Clear search") { searchModel.query = "" }
                    .buttonStyle(.main)
                    .accessibilityIdentifier("clear-search")
            }
        }
    }

    /// A chat found by its text opens at that text, others as from the list.
    private func open(_ hit: ChatHit) {
        if let message = hit.message {
            open(message, in: hit.conversation)
        } else {
            include(hit.conversation)
            selectConversation(hit.id)
        }
    }

    private func open(_ message: MessageHit) {
        let chat = searchModel.chats.first { $0.id == message.conversationID }
        open(message, in: chat?.conversation ?? message.conversation)
    }

    private func open(_ message: MessageHit, in conversation: LibreChatDomain.Conversation) {
        include(conversation)
        selectMessage(message.id, conversation.id, searchModel.words)
    }

    /// A hit can know less of a chat than the list, such as its project or
    /// agent, so what the list has stays.
    private func include(_ conversation: LibreChatDomain.Conversation) {
        guard model.conversation(withID: conversation.id) == nil else { return }
        model.includeConversation(conversation)
    }
}
