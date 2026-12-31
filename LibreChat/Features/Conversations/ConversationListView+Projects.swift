import LibreChatDomain
import SwiftUI

extension ConversationListView {
    private func loadProjectChats(for project: ChatProject) async {
        guard appModel.canUseProjects, let repository = appModel.repository else { return }
        loadingProjectChats.insert(project.id)
        defer { loadingProjectChats.remove(project.id) }
        guard let page = try? await repository.projectConversations(
            projectID: project.id,
            limit: 25
        ) else { return }
        let known = Set(model.listedConversations.filter { $0.projectID == project.id }.map(\.id))
        for conversation in page.conversations where !known.contains(conversation.id) {
            withAnimation(.snappy(duration: 0.2)) {
                model.includeConversation(conversation)
            }
        }
    }

    func renameProject(_ project: ChatProject, to name: String) async {
        guard appModel.canUseProjects, let repository = appModel.repository else { return }
        let originatingProfileID = appModel.selectedServer?.id
        let originatingAccountID = appModel.user?.id
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        do {
            _ = try await repository.updateProject(
                id: project.id,
                input: UpdateChatProjectInput(name: trimmed)
            )
        } catch is CancellationError {
            return
        } catch {
            if error.isUnauthorized { await appModel.expireSession(
                for: originatingProfileID,
                originatingAccountID: originatingAccountID
            ) }
        }
        await menuDirectories.load(
            repository: appModel.repository,
            isOffline: appModel.isOffline,
            canUseBookmarks: appModel.canUseBookmarks,
            canUseProjects: appModel.canUseProjects,
            onUnauthorized: appModel.expireSessionCallback()
        )
    }

    func deleteProject(_ project: ChatProject) async {
        guard appModel.canUseProjects, let repository = appModel.repository else { return }
        let originatingProfileID = appModel.selectedServer?.id
        let originatingAccountID = appModel.user?.id
        do {
            _ = try await repository.deleteProject(id: project.id)
            expandedProjectIDs.remove(project.id)
        } catch is CancellationError {
            return
        } catch {
            if error.isUnauthorized { await appModel.expireSession(
                for: originatingProfileID,
                originatingAccountID: originatingAccountID
            ) }
        }
        // The dropped project's chats are unassigned server-side; refresh
        // both the directory and the list so its rows and nested chats leave.
        await menuDirectories.load(
            repository: appModel.repository,
            isOffline: appModel.isOffline,
            canUseBookmarks: appModel.canUseBookmarks,
            canUseProjects: appModel.canUseProjects,
            onUnauthorized: appModel.expireSessionCallback()
        )
        await model.reload()
    }

    /// LibreChat-web's sidebar Projects section: collapsible folder rows
    /// with inline conversations, above pinned chats. New Project lives in
    /// the compact "+" beside the section label.
    @ViewBuilder
    var projectsSection: some View {
        if appModel.canUseProjects {
            Section {
                projectsSectionHeader
            }
            .listSectionSeparator(.hidden)

            Section {
                ForEach(menuDirectories.projects) { project in
                    projectRow(project)
                }
            }
        }
    }

    private var projectsSectionHeader: some View {
        HStack {
            Text("Projects")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 8)
            Button {
                guard appModel.canUseProjects else { return }
                isShowingProjects = true
            } label: {
                Image(systemName: appModel.canCreateProjects ? "plus" : "folder")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 24, height: 24)
                    .background(.fill.quaternary, in: Circle())
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(appModel.canCreateProjects ? "New project" : "Browse projects")
            .accessibilityHint("Opens the project browser.")
            .accessibilityIdentifier(appModel.canCreateProjects ? "projects-new-project" : "projects-browse")
        }
        .padding(.leading, 8)
        .padding(.trailing, 4)
        .padding(.top, 6)
        .padding(.bottom, 2)
        .background(Color(uiColor: .systemBackground))
        .accessibilityElement(children: .contain)
    }

    private func projectRow(_ project: ChatProject) -> some View {
        let isExpanded = expandedProjectIDs.contains(project.id)
        return Group {
            Button {
                withAnimation(.spring(response: 0.32, dampingFraction: 0.9)) {
                    if isExpanded {
                        expandedProjectIDs.remove(project.id)
                    } else {
                        expandedProjectIDs.insert(project.id)
                        Task { await loadProjectChats(for: project) }
                    }
                }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "chevron.right")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.tertiary)
                        .rotationEffect(.degrees(isExpanded ? 90 : 0))
                    Image(systemName: "folder")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Text(project.name)
                        .font(.callout)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                }
                .frame(maxWidth: .infinity, minHeight: 34, alignment: .leading)
                .padding(.horizontal, 10)
                .padding(.vertical, 3)
                .background(
                    Color.primary.opacity(0.05),
                    in: RoundedRectangle(cornerRadius: 18, style: .continuous)
                )
                .contentShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
            }
            .buttonStyle(.plain)
            .contextMenu {
                Button("Open project", systemImage: "folder") {
                    guard appModel.canUseProjects else { return }
                isShowingProjects = true
                }
                Button("New chat in project", systemImage: "square.and.pencil") {
                    Task { await startNewChatInProject(project) }
                }
                Divider()
                Button("Rename project", systemImage: "pencil") {
                    projectNameDraft = project.name
                    projectBeingRenamed = project
                }
                .disabled(appModel.isOffline)
                Button("Delete project", systemImage: "trash", role: .destructive) {
                    projectPendingDeletion = project
                }
                .disabled(appModel.isOffline)
            }
            .accessibilityLabel(project.name)
            .accessibilityValue(isExpanded ? "Expanded" : "Collapsed")
            .accessibilityHint("Shows this project's recent conversations.")
            .accessibilityActions {
                Button("Open project") {
                    guard appModel.canUseProjects else { return }
                    isShowingProjects = true
                }
                Button("New chat in project") {
                    Task { await startNewChatInProject(project) }
                }
                if !appModel.isOffline {
                    Button("Rename project") {
                        projectNameDraft = project.name
                        projectBeingRenamed = project
                    }
                    Button("Delete project") {
                        projectPendingDeletion = project
                    }
                }
            }
            .accessibilityIdentifier("project-row-\(project.id.rawValue)")
            .listRowInsets(EdgeInsets(top: 0, leading: 12, bottom: 0, trailing: 12))
            // Collapsed or expanded, the folder row never shows a dangling
            // bottom separator, the expanded children carry their own hidden
            // separators, so the row's default one would render as a stray
            // line under collapsed projects only.
            .listRowSeparator(.hidden)

            if isExpanded {
                projectConversations(for: project)
            }
        }
    }

    @ViewBuilder
    private func projectConversations(for project: ChatProject) -> some View {
        let conversations = model.listedConversations.filter { $0.projectID == project.id }
        if conversations.isEmpty && loadingProjectChats.contains(project.id) {
            HStack(spacing: 8) {
                ProgressView()
                    .controlSize(.small)
                Text("Loading chats…")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, minHeight: 34, alignment: .leading)
            .padding(.leading, 26)
            .listRowInsets(EdgeInsets(top: 1, leading: 8, bottom: 1, trailing: 8))
            .listRowSeparator(.hidden)
            .listRowBackground(Color.clear)
        } else if conversations.isEmpty {
            Text("No chats in this project yet")
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, minHeight: 34, alignment: .leading)
                .padding(.leading, 26)
                .listRowInsets(EdgeInsets(top: 1, leading: 8, bottom: 1, trailing: 8))
                .listRowSeparator(.hidden)
                .listRowBackground(Color.clear)
        }
        ForEach(conversations.prefix(8)) { conversation in
            Button {
                selectConversation(conversation.id)
            } label: {
                ConversationRow(
                    conversation: conversation,
                    targetOption: sidebarIconOption(for: conversation),
                    pullRequest: pullRequestMarks.marks[conversation.id]
                )
                    .frame(maxWidth: .infinity, minHeight: 34, alignment: .leading)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 3)
                    .background(
                        selectedConversationID == conversation.id
                            ? Color.primary.opacity(0.09)
                            : Color.clear,
                        in: RoundedRectangle(cornerRadius: 18, style: .continuous)
                    )
            }
            .buttonStyle(.plain)
            .contentShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
            .accessibilityAddTraits(selectedConversationID == conversation.id ? .isSelected : [])
            .accessibilityIdentifier("conversation-\(conversation.id.rawValue)")
            .listRowInsets(EdgeInsets(top: 1, leading: 14, bottom: 1, trailing: 8))
            .listRowSeparator(.hidden)
            .listRowBackground(
                selectedConversationID == conversation.id
                    ? Color.accentColor.opacity(0.16)
                    : Color.clear
            )
        }
        if conversations.isEmpty {
            Text("No project chats yet")
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.leading, 26)
                .listRowInsets(EdgeInsets(top: 0, leading: 26, bottom: 0, trailing: 12))
        }
        if conversations.count > 8 {
            Button {
                guard appModel.canUseProjects else { return }
                isShowingProjects = true
            } label: {
                Text("Show all")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
            }
            .listRowInsets(EdgeInsets(top: 0, leading: 26, bottom: 0, trailing: 12))
        }
    }

    private func startNewChatInProject(_ project: ChatProject) async {
        guard appModel.canUseProjects else { return }
        await model.loadTargets()
        guard appModel.canUseProjects, let option = model.targetCatalog?.effectiveDefaultOption
            ?? model.targetCatalog?.options.first else { return }
        guard let canvas = await model.createConversation(
            title: "New Chat",
            target: option,
            projectID: project.id
        ) else { return }
        selectConversation(canvas.id)
    }
}
