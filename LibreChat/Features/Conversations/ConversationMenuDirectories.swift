import LibreChatDomain
import SwiftUI

/// Preloaded project/bookmark directories shared by every surface that shows
/// conversation command menus (the list's context menu and the chat screen's
/// actions menu). SwiftUI menus cannot fill content asynchronously after
/// presentation, so each owner preloads via `.task` once a session exists.
@MainActor
@Observable
final class ConversationMenuDirectories {
    private(set) var projects: [ChatProject] = []
    private(set) var tags: [ConversationTag] = []

    func load(
        repository: LibreChatRepository?,
        isOffline: Bool,
        canUseBookmarks: Bool,
        canUseProjects: Bool,
        onUnauthorized: @MainActor () async -> Void
    ) async {
        if !canUseProjects { projects = [] }
        guard let repository, !isOffline else { return }
        // Projects are capability-gated: deployments without the feature must
        // not receive /api/projects requests from mere menu preloading.
        async let projectsPage: ChatProjectPage? = canUseProjects
            ? repository.projects(options: ChatProjectListOptions(
                cursor: nil,
                limit: 100,
                sortBy: .name,
                sortDirection: .ascending,
                search: nil
            ))
            : nil
        async let loadedTags = canUseBookmarks
            ? repository.conversationTags().sorted {
                if $0.position != $1.position { return $0.position < $1.position }
                return $0.tag.localizedCaseInsensitiveCompare($1.tag) == .orderedAscending
            }
            : []

        do {
            if let page = try await projectsPage, !Task.isCancelled {
                projects = page.projects.sorted {
                    $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
                }
            }
        } catch is CancellationError {
        } catch {
            if error.isUnauthorized { await onUnauthorized() }
            projects = []
        }
        do {
            tags = try await loadedTags
        } catch is CancellationError {
        } catch {
            if error.isUnauthorized { await onUnauthorized() }
            tags = []
        }
    }
}
