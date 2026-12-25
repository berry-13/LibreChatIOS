import LibreChatDomain
import SwiftUI

/// Pin on one side, archive and delete on the other. Both removals need a tap
/// on their button, and deleting asks first.
struct ConversationSwipeActions: ViewModifier {
    let conversation: LibreChatDomain.Conversation
    let isOffline: Bool
    let model: ConversationListModel
    let onDelete: () -> Void

    func body(content: Content) -> some View {
        content
            .swipeActions(edge: .leading) {
                if !isOffline, !conversation.id.isLocalDraft {
                    let isPinned = conversation.pinned == true
                    Button(isPinned ? "Unpin" : "Pin", systemImage: isPinned ? "pin.slash" : "pin") {
                        Task { await model.setPinned(conversation, pinned: !isPinned) }
                    }
                    .tint(.orange)
                }
            }
            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                if !isOffline || conversation.id.isLocalDraft {
                    // Not a destructive role: the list would remove the row
                    // before the question is answered.
                    Button("Delete", systemImage: "trash", action: onDelete)
                        .tint(.red)
                }
                if !isOffline, !conversation.id.isLocalDraft {
                    Button("Archive", systemImage: "archivebox") {
                        Task { await model.archive(conversation) }
                    }
                    .tint(.blue)
                }
            }
    }
}
