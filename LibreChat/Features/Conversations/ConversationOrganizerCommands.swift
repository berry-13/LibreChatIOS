import LibreChatDomain
import SwiftUI

/// The organizer submenus ("Move to project", "Bookmarks") and their inline
/// mutations, shared verbatim between the conversation list's context menu
/// and an existing chat's actions menu.
@MainActor
struct ConversationOrganizerCommands {
    let conversation: LibreChatDomain.Conversation
    let directories: ConversationMenuDirectories
    let repository: LibreChatRepository?
    let listModel: ConversationListModel
    let isOffline: Bool
    let canUseBookmarks: Bool
    let onUnauthorized: @MainActor () async -> Void

    @ViewBuilder
    var moveToProjectSection: some View {
        Menu {
            Button {
                move(toProject: nil)
            } label: {
                Label("No project", systemImage: "tray")
            }
            ForEach(directories.projects) { project in
                Button {
                    move(toProject: project.id)
                } label: {
                    Label(
                        project.name,
                        systemImage: conversation.projectID == project.id ? "checkmark" : "folder"
                    )
                }
            }
            if directories.projects.isEmpty {
                Text("No projects yet")
            }
        } label: {
            Label("Move to project", systemImage: "folder")
        }
        .disabled(isOffline || conversation.id.isLocalDraft)
    }

    @ViewBuilder
    var bookmarksSection: some View {
        if canUseBookmarks {
            Menu {
                ForEach(directories.tags) { tag in
                    Button {
                        toggleBookmark(tag.tag)
                    } label: {
                        Label(
                            tag.tag,
                            systemImage: (conversation.tags ?? []).contains(tag.tag)
                                ? "bookmark.fill"
                                : "bookmark"
                        )
                    }
                }
                if directories.tags.isEmpty {
                    Text("No bookmarks yet")
                }
            } label: {
                Label("Bookmarks", systemImage: "bookmark")
            }
            .disabled(isOffline || conversation.id.isLocalDraft)
        }
    }

    private func move(toProject projectID: ProjectID?) {
        guard let repository else { return }
        Task {
            do {
                let assignment = try await repository.assignConversation(
                    id: conversation.id,
                    to: projectID
                )
                listModel.includeConversation(assignment.conversation)
            } catch is CancellationError {
            } catch {
                if error.isUnauthorized { await onUnauthorized() }
                listModel.reportOperationError(error.userFacingMessage)
            }
        }
    }

    private func toggleBookmark(_ name: String) {
        guard let repository else { return }
        var updatedNames = conversation.tags ?? []
        if let index = updatedNames.firstIndex(of: name) {
            updatedNames.remove(at: index)
        } else {
            updatedNames.append(name)
        }
        Task {
            do {
                let finalNames = try await repository.replaceConversationTags(
                    conversationID: conversation.id,
                    tags: updatedNames
                )
                var updated = conversation
                updated.tags = finalNames
                listModel.includeConversation(updated)
            } catch is CancellationError {
            } catch {
                if error.isUnauthorized { await onUnauthorized() }
                listModel.reportOperationError(error.userFacingMessage)
            }
        }
    }
}
