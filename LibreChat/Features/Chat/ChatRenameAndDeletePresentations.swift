import DesignKit
import LibreChatDomain
import SwiftUI

/// Rename alert and delete confirmation for the chat screen's conversation
/// commands, kept out of the main body so its expression stays type-checkable.
struct ChatRenameAndDeletePresentations: ViewModifier {
    @Binding var conversationToRename: LibreChatDomain.Conversation?
    @Binding var renameTitle: String
    @Binding var conversationToDelete: LibreChatDomain.Conversation?
    let rename: @MainActor (LibreChatDomain.Conversation, String) -> Void
    let delete: @MainActor (LibreChatDomain.Conversation) -> Void

    func body(content: Content) -> some View {
        content
            .alert("Rename chat", isPresented: Binding(
                get: { conversationToRename != nil },
                set: { if !$0 { conversationToRename = nil } }
            )) {
                TextField("Title", text: $renameTitle)
                Button("Cancel", role: .cancel) { conversationToRename = nil }
                Button("Save") {
                    guard let conversation = conversationToRename else { return }
                    conversationToRename = nil
                    rename(conversation, renameTitle)
                }
                .disabled(renameTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            } message: {
                Text("The new title will be saved to this LibreChat server.")
            }
            .confirmationDialog(
                "Delete this conversation?",
                isPresented: Binding(
                    get: { conversationToDelete != nil },
                    set: { if !$0 { conversationToDelete = nil } }
                ),
                titleVisibility: .visible
            ) {
                Button("Delete chat", role: .destructive) {
                    guard let conversation = conversationToDelete else { return }
                    conversationToDelete = nil
                    delete(conversation)
                }
                Button("Cancel", role: .cancel) { conversationToDelete = nil }
            } message: {
                Text("The conversation and its messages are removed from the server.")
            }
    }
}
