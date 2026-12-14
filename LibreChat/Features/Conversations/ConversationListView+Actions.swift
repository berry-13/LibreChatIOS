import LibreChatDomain
import SwiftUI

extension ConversationListView {
    @ViewBuilder
    func conversationActions(
        for conversation: LibreChatDomain.Conversation
    ) -> some View {
        Button(conversation.pinned == true ? "Unpin" : "Pin", systemImage: "pin") {
            Task {
                await model.setPinned(conversation, pinned: conversation.pinned != true)
            }
        }
        .disabled(appModel.isOffline || conversation.id.isLocalDraft)

        // The chat on screen is read by definition, so it never offers this.
        if !conversation.isUnseen, selectedConversationID != conversation.id,
           !conversation.id.isLocalDraft {
            Button("Mark as unread", systemImage: "envelope.badge") {
                Task { await model.markUnread(conversation) }
            }
            .disabled(appModel.isOffline || model.isAcknowledging(conversation.id))
        }

        Button("Rename", systemImage: "pencil") {
            renameTitle = conversation.title
            conversationToRename = conversation
        }
        .disabled(appModel.isOffline || conversation.id.isLocalDraft)

        Button("Duplicate", systemImage: "square.on.square") {
            conversationToDuplicate = conversation
        }
        .disabled(
            appModel.isOffline
                || conversation.id.isLocalDraft
                || model.isDuplicationLocked(conversation)
        )
        .accessibilityHint(
            model.isDuplicationLocked(conversation)
                ? "Refresh conversations before trying again because the previous copy result was uncertain."
                : "Creates a new server conversation with copied history."
        )

        // Each organizer is its own submenu so the action completes inline
        // instead of presenting an assignment dialog.
        let organizer = ConversationOrganizerCommands(
            conversation: conversation,
            directories: menuDirectories,
            repository: appModel.repository,
            listModel: model,
            isOffline: appModel.isOffline,
            canUseBookmarks: appModel.canUseBookmarks,
            onUnauthorized: appModel.expireSessionCallback()
        )
        if appModel.canUseProjects { organizer.moveToProjectSection }
        organizer.bookmarksSection

        Button("Archive", systemImage: "archivebox") {
            Task { await model.archive(conversation) }
        }
        .disabled(appModel.isOffline || conversation.id.isLocalDraft)

        Divider()

        Button(role: .destructive) {
            conversationToDelete = conversation
        } label: {
            Label("Delete", systemImage: "trash")
        }
        .disabled(appModel.isOffline && !conversation.id.isLocalDraft)
    }
}
