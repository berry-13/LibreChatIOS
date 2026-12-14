import DesignKit
import LibreChatDomain
import LibreChatProtocol
import SwiftUI

extension ChatView {
    // MARK: - Conversation menu

    @ViewBuilder
    var conversationCommandSections: some View {
        let organizer = ConversationOrganizerCommands(
            conversation: model.conversation,
            directories: menuDirectories,
            repository: repository,
            listModel: conversationListModel,
            isOffline: isOffline(),
            canUseBookmarks: canUseBookmarks(),
            onUnauthorized: onUnauthorized
        )

        Button {
            conversationToRename = model.conversation
        } label: {
            Label("Rename", systemImage: "pencil")
        }
        .disabled(isOffline() || model.conversation.id.isLocalDraft)

        Button {
            Task {
                await conversationListModel.setPinned(
                    model.conversation,
                    pinned: model.conversation.pinned != true
                )
            }
        } label: {
            Label(
                model.conversation.pinned == true ? "Unpin" : "Pin",
                systemImage: model.conversation.pinned == true ? "pin.slash" : "pin"
            )
        }
        .disabled(isOffline() || model.conversation.id.isLocalDraft)

        playgroundMenuItem
        Button {
            isShowingSession = true
        } label: {
            Label("Session", systemImage: "square.stack.3d.up")
        }
        .disabled(isOffline() || model.conversation.id.isLocalDraft)
        compactionMenuItem

        if canUseProjects() { organizer.moveToProjectSection }
        organizer.bookmarksSection

        let fileRows = ChatFileRow.collect(model.messages)
        if !fileRows.isEmpty {
            Button {
                chatFilesSelection = ChatFilesSelection(rows: fileRows)
            } label: {
                Label("Files", systemImage: "doc.on.doc")
            }
            .disabled(isOffline() || model.conversation.id.isLocalDraft)
        }

        Button {
            Task { await conversationListModel.archive(model.conversation) }
        } label: {
            Label("Archive", systemImage: "archivebox")
        }
        .disabled(isOffline() || model.conversation.id.isLocalDraft)

        Button(role: .destructive) {
            conversationToDelete = model.conversation
        } label: {
            Label("Delete", systemImage: "trash")
        }
    }

    var conversationMenuLoadKey: String {
        "\(model.conversation.id.rawValue)|\(canUseBookmarks())|\(canUseProjects())|\(isOffline())"
    }
}
