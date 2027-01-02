import LibreChatDomain
import SwiftUI

extension ConversationListView {
    @ViewBuilder
    var searchResults: some View {
        if let problem = searchModel.problem {
            ConversationListNotice(
                text: problem == .noConnection
                    ? "No connection. Showing saved chats only."
                    : "Search does not work right now. Showing saved chats only.",
                systemImage: problem == .noConnection ? "wifi.slash" : "exclamationmark.triangle"
            ) { searchModel.retry() }
            .disabled(searchModel.state == .searching)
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
                .modifier(OpenedHitMark(isOpen: selectedConversationID == hit.id))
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
                .modifier(OpenedHitMark(isOpen: isOpen(message)))
                .accessibilityIdentifier("search-message-\(message.id.rawValue)")
            }
        }

        searchStatus
    }

    private func isOpen(_ message: MessageHit) -> Bool {
        searchModel.openedMessageID == message.id && selectedConversationID == message.conversationID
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
            ConversationListNotice(text: message, systemImage: "exclamationmark.triangle") {
                Task { await searchModel.loadMoreAgain() }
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
                Text("Only saved chats can be searched now.")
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
            searchModel.openedMessageID = nil
            include(hit.conversation)
            selectConversation(hit.id)
        }
    }

    private func open(_ message: MessageHit) {
        let chat = searchModel.chats.first { $0.id == message.conversationID }
        open(message, in: chat?.conversation ?? message.conversation)
    }

    private func open(_ message: MessageHit, in conversation: LibreChatDomain.Conversation) {
        searchModel.openedMessageID = message.id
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

/// The hit that is open beside the search, marked as in the list.
private struct OpenedHitMark: ViewModifier {
    let isOpen: Bool

    func body(content: Content) -> some View {
        content
            .listRowBackground(
                isOpen
                    ? RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .fill(Color.primary.opacity(0.09))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1)
                    : nil
            )
            // The lines would show above and below the rounded corners.
            .listRowSeparator(isOpen ? .hidden : .automatic)
            .accessibilityAddTraits(isOpen ? .isSelected : [])
    }
}

/// The same retry row above saved chats and search results.
struct ConversationListNotice: View {
    let text: String
    let systemImage: String
    var retryIdentifier = "search-try-again"
    let retry: () -> Void
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        // Beside each other large text would be squeezed into a narrow column.
        if dynamicTypeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 10) {
                message
                retryButton
            }
        } else {
            HStack(spacing: 12) {
                message
                retryButton
                    .layoutPriority(1)
            }
        }
    }

    private var message: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: systemImage).accessibilityHidden(true)
            Text(text)
        }
        .font(.footnote)
        .foregroundStyle(Color.hint)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var retryButton: some View {
        // Bordered buttons inside AnyLayout/HStack in a List row miss taps at
        // standard text sizes; borderless keeps the row from swallowing them.
        Button(action: retry) {
            Text("Try again")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(isEnabled ? Color.primary : Color.secondary)
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(.fill.secondary, in: Capsule())
                .frame(minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .accessibilityValue(isEnabled ? "" : "Refreshing")
        .accessibilityHint("Tries loading again.")
        .accessibilityIdentifier(retryIdentifier)
    }
}
