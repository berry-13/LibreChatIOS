import LibreChatDomain
import SwiftUI

extension ConversationListView {
    @ViewBuilder
    var searchResults: some View {
        Picker("Search in", selection: $searchModel.scope) {
            ForEach(SearchModel.Scope.allCases) { scope in
                Text(scope.rawValue).tag(scope)
            }
        }
        .pickerStyle(.segmented)
        .accessibilityIdentifier("search-scope-picker")
        .listRowBackground(Color.clear)
        .accessibilityHint("Choose whether to search conversation titles or message content.")

        if case .searching = searchModel.state {
            HStack(spacing: 10) {
                ProgressView()
                Text("Searching…")
                    .foregroundStyle(.secondary)
            }
            .listRowBackground(Color.clear)
            .accessibilityElement(children: .combine)
        }

        switch searchModel.state {
        case .idle:
            EmptyView()
        case let .failed(message) where visibleSearchResultCount == 0:
            ContentUnavailableView {
                Label("Search unavailable", systemImage: "magnifyingglass")
            } description: {
                Text(message)
            } actions: {
                Button("Try again") { searchModel.retry() }
            }
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
        case .loaded where visibleSearchResultCount == 0:
            ContentUnavailableView.search(text: searchModel.normalizedQuery)
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
        default:
            if searchModel.scope == .conversations {
                ForEach(searchModel.conversationResults) { conversation in
                    Button {
                        openSearchConversation(conversation)
                    } label: {
                        ConversationRow(conversation: conversation)
                    }
                    .buttonStyle(.plain)
                    .contentShape(Rectangle())
                    .disabled(searchModel.resultsAreStale)
                    .opacity(searchModel.resultsAreStale ? 0.55 : 1)
                    .task { await searchModel.loadMoreIfNeeded(after: conversation) }
                    .accessibilityIdentifier("search-conversation-\(conversation.id.rawValue)")
                }
                if searchModel.isLoadingMore {
                    HStack { Spacer(); ProgressView(); Spacer() }
                        .listRowSeparator(.hidden)
                }
            } else {
                ForEach(searchModel.messageResults) { result in
                    Button {
                        openMessageSearchResult(result)
                    } label: {
                        MessageSearchRow(result: result)
                    }
                    .buttonStyle(.plain)
                    .contentShape(Rectangle())
                    .disabled(searchModel.resultsAreStale)
                    .opacity(searchModel.resultsAreStale ? 0.55 : 1)
                    .accessibilityIdentifier("search-message-\(result.id.rawValue)")
                }
            }
        }

        if let message = searchModel.paginationError {
            Label(message, systemImage: "exclamationmark.triangle.fill")
                .font(.caption)
                .foregroundStyle(.secondary)
                .listRowBackground(Color.clear)
        }
    }

    private var visibleSearchResultCount: Int {
        switch searchModel.scope {
        case .conversations: searchModel.conversationResults.count
        case .messages: searchModel.messageResults.count
        }
    }

    private func openSearchConversation(_ conversation: LibreChatDomain.Conversation) {
        model.includeConversation(conversation)
        selectConversation(conversation.id)
    }

    private func openMessageSearchResult(_ result: MessageSearchResult) {
        let conversation = LibreChatDomain.Conversation(
            id: result.message.conversationID,
            title: result.conversationTitle,
            model: result.model,
            updatedAt: result.message.createdAt,
            target: result.endpoint.map { ConversationTarget(endpoint: $0, model: result.model) }
        )
        model.includeConversation(conversation)
        selectMessage(result.message.id, conversation.id)
    }

}
