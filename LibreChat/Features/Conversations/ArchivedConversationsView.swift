import LibreChatDomain
import SwiftUI

struct ArchivedConversationsView: View {
    @State private var model: ArchivedConversationListModel
    @State private var conversationToDelete: LibreChatDomain.Conversation?
    let onUnarchived: @MainActor (LibreChatDomain.Conversation) -> Void
    let onOpen: @MainActor (LibreChatDomain.Conversation) -> Void

    init(
        repository: any ConversationListFeatureRepository,
        onUnauthorized: @escaping @MainActor () async -> Void,
        onUnarchived: @escaping @MainActor (LibreChatDomain.Conversation) -> Void,
        onOpen: @escaping @MainActor (LibreChatDomain.Conversation) -> Void
    ) {
        _model = State(initialValue: ArchivedConversationListModel(
            repository: repository,
            onUnauthorized: onUnauthorized
        ))
        self.onUnarchived = onUnarchived
        self.onOpen = onOpen
    }

    var body: some View {
        NavigationStack {
            Group {
                switch model.state {
                case .idle, .loading:
                    SkeletonListView(count: 9, accessibilityLabel: "Loading archived chats")
                case let .failed(message):
                    ContentUnavailableView {
                        Label("Archived chats unavailable", systemImage: "archivebox")
                    } description: {
                        Text(message)
                    } actions: {
                        Button("Try again") { Task { await model.reload() } }
                    }
                case .loaded where model.conversations.isEmpty:
                    ContentUnavailableView(
                        "No archived chats",
                        systemImage: "archivebox",
                        description: Text("Chats you archive will appear here.")
                    )
                case .loaded:
                    List(model.conversations) { conversation in
                        Button {
                            onOpen(conversation)
                        } label: {
                            ConversationRow(conversation: conversation)
                        }
                        .buttonStyle(.plain)
                        .accessibilityHint("Opens the archived conversation for reading.")
                        .accessibilityIdentifier("archived-conversation-\(conversation.id.rawValue)")
                        .task { await model.loadMoreIfNeeded(after: conversation) }
                            .swipeActions(edge: .leading) {
                                Button("Unarchive", systemImage: "tray.and.arrow.up") {
                                    Task {
                                        guard let restored = await model.unarchive(conversation) else { return }
                                        onUnarchived(restored)
                                    }
                                }
                                .tint(.blue)
                            }
                            .swipeActions {
                                Button("Delete", role: .destructive) {
                                    conversationToDelete = conversation
                                }
                            }
                            .disabled(model.operationID == conversation.id)
                    }
                    .refreshable { await model.reload() }
                }
            }
            .navigationTitle("Archived chats")
            .navigationBarTitleDisplayMode(.inline)
            .overlay(alignment: .bottom) {
                if let errorMessage = model.errorMessage {
                    Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .adaptiveSurface(in: Capsule())
                        .padding()
                }
            }
            .task { await model.loadIfNeeded() }
            .confirmationDialog(
                "Delete this archived conversation?",
                isPresented: Binding(
                    get: { conversationToDelete != nil },
                    set: { if !$0 { conversationToDelete = nil } }
                ),
                titleVisibility: .visible
            ) {
                Button("Delete", role: .destructive) {
                    guard let conversation = conversationToDelete else { return }
                    conversationToDelete = nil
                    Task { await model.delete(conversation) }
                }
                Button("Cancel", role: .cancel) { conversationToDelete = nil }
            } message: {
                Text("This removes the conversation and its server history. This action cannot be undone.")
            }
        }
    }
}
