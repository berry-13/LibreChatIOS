import LibreChatDomain
import SwiftUI

struct ConversationListView: View {
    @Bindable var model: ConversationListModel
    @Bindable var searchModel: SearchModel
    let appModel: AppModel
    @Binding var selectedConversationID: ConversationID?
    let selectConversation: (ConversationID) -> Void
    let selectMessage: (MessageID, ConversationID, SearchWords) -> Void
    @State private var isShowingSettings = false
    @State var pullRequestMarks = ConversationPullRequestMarks()
    @State private var paginationErrorAnnouncement = AccessibilityAnnouncementState()
    @Environment(\.scenePhase) private var scenePhase
    @State var isShowingProjects = false
    @State var conversationToDelete: LibreChatDomain.Conversation?
    @State var projectBeingRenamed: ChatProject?
    @State var projectNameDraft = ""
    @State var projectPendingDeletion: ChatProject?
    @State var conversationToRename: LibreChatDomain.Conversation?
    @State var conversationToDuplicate: LibreChatDomain.Conversation?
    @State var renameTitle = ""
    /// Inline context-menu directories, preloaded so the submenus are filled
    /// the moment a long-press presents them (menus cannot load async content
    /// after presentation).
    @State var menuDirectories = ConversationMenuDirectories()
    @State var expandedProjectIDs: Set<ProjectID> = []
    /// Folders fetch their own chats from the project endpoint; the flat
    /// list sync cannot be relied on to carry project membership on every
    /// LibreChat version.
    @State var loadingProjectChats: Set<ProjectID> = []

    var body: some View {
        Group { stateContent }
        .searchable(
            text: $searchModel.query,
            placement: .navigationBarDrawer(displayMode: .always),
            prompt: "Search chats and messages"
        )
        .searchScopes($searchModel.scope) {
            ForEach(SearchModel.Scope.allCases) { scope in
                Text(scope.rawValue).tag(scope)
            }
        }
        .task(id: PullRequestMarksKey(
            account: appModel.user?.id,
            conversations: model.conversations.map(\.id),
            // A reload with the same rows is still a chance to refresh stale marks.
            listedAt: model.freshness,
            isActive: scenePhase == .active
        )) {
            await pullRequestMarks.load(
                repository: appModel.repository,
                account: appModel.user?.id,
                conversations: model.conversations,
                isActive: scenePhase == .active
            )
        }
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                AccountToolbarButton(appModel: appModel) {
                    isShowingSettings = true
                }
            }
            ToolbarItem(placement: .primaryAction) {
                Button("New chat", systemImage: "square.and.pencil") {
                    Task { await startNewChatFromList() }
                }
                .accessibilityHint("Starts a fresh chat with the most recently used model or agent.")
                .accessibilityIdentifier("new-chat-button")
            }
        }
        .navigationTitle("Chats")
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: searchModel.query) { _, _ in searchModel.queryChanged() }
        .onChange(of: model.paginationError) { _, message in announcePaginationError(message) }
        .sheet(isPresented: $isShowingSettings) {
            SettingsView(
                appModel: appModel,
                conversationListModel: model,
                openConversation: { conversation in
                    isShowingSettings = false
                    model.includeConversation(conversation)
                    selectConversation(conversation.id)
                },
                includeConversation: { conversation in
                    model.includeConversation(conversation)
                }
            )
        }
        .sheet(isPresented: $isShowingProjects) {
            if let repository = appModel.repository {
                NavigationStack {
                    ProjectsView(appModel: appModel, repository: repository) { conversation in
                        if conversation.id.isLocalDraft {
                            model.registerUnsentCanvas(conversation)
                        }
                        model.includeConversation(conversation)
                        isShowingProjects = false
                        selectConversation(conversation.id)
                    }
                }
            }
        }
        .alert("Rename chat", isPresented: Binding(
            get: { conversationToRename != nil },
            set: { if !$0 { conversationToRename = nil } }
        )) {
            TextField("Title", text: $renameTitle)
            Button("Cancel", role: .cancel) { conversationToRename = nil }
            Button("Save") {
                guard let conversation = conversationToRename else { return }
                conversationToRename = nil
                Task { await model.rename(conversation, title: renameTitle) }
            }
            .disabled(renameTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        } message: {
            Text("The new title will be saved to this LibreChat server.")
        }
        // An alert, because a dialog points its arrow at some other chat.
        .alert(
            deleteQuestion,
            isPresented: Binding(
                get: { conversationToDelete != nil },
                set: { if !$0 { conversationToDelete = nil } }
            )
        ) {
            Button("Delete", role: .destructive) {
                guard let conversation = conversationToDelete else { return }
                conversationToDelete = nil
                Task {
                    if model.draftCanvases.contains(where: { $0.id == conversation.id }) {
                        await model.discardDraftCanvas(conversation.id)
                    } else {
                        await model.delete(conversation)
                    }
                }
            }
            Button("Cancel", role: .cancel) { conversationToDelete = nil }
        } message: {
            Text(
                conversationToDelete?.id.isLocalDraft == true
                    ? "This removes the unsent draft from this device."
                    : "This removes the conversation and its server history. This action cannot be undone."
            )
        }
        .confirmationDialog(
            "Duplicate this conversation?",
            isPresented: Binding(
                get: { conversationToDuplicate != nil },
                set: { if !$0 { conversationToDuplicate = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("Duplicate") {
                guard let conversation = conversationToDuplicate,
                      let profileID = appModel.selectedServer?.id,
                      let accountID = appModel.user?.id else { return }
                conversationToDuplicate = nil
                Task {
                    if let copy = await model.duplicate(
                        conversation,
                        profileID: profileID,
                        accountID: accountID
                    ) {
                        selectConversation(copy.id)
                    }
                }
            }
            Button("Cancel", role: .cancel) { conversationToDuplicate = nil }
        } message: {
            Text("This creates one server-side copy with fresh message identities. If the connection drops after submission, refresh conversations before trying again.")
        }
        .alert("Rename project", isPresented: Binding(
            get: { projectBeingRenamed != nil },
            set: { if !$0 { projectBeingRenamed = nil } }
        )) {
            TextField("Name", text: $projectNameDraft)
            Button("Cancel", role: .cancel) { projectBeingRenamed = nil }
            Button("Save") {
                guard let project = projectBeingRenamed else { return }
                projectBeingRenamed = nil
                Task { await renameProject(project, to: projectNameDraft) }
            }
            .disabled(projectNameDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        } message: {
            Text("The new name is saved to this LibreChat server.")
        }
        .confirmationDialog(
            "Delete \(projectPendingDeletion?.name ?? "project")?",
            isPresented: Binding(
                get: { projectPendingDeletion != nil },
                set: { if !$0 { projectPendingDeletion = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("Delete project", role: .destructive) {
                guard let project = projectPendingDeletion else { return }
                projectPendingDeletion = nil
                Task { await deleteProject(project) }
            }
            Button("Cancel", role: .cancel) { projectPendingDeletion = nil }
        } message: {
            Text("Its conversations remain in LibreChat and become unassigned.")
        }
    }

    private var deleteQuestion: String {
        guard let conversation = conversationToDelete else { return "Delete this conversation?" }
        return conversation.id.isLocalDraft ? "Delete this draft?" : "Delete “\(conversation.title)”?"
    }

    private struct ConversationSection: Identifiable {
        let title: String
        var conversations: [LibreChatDomain.Conversation]
        var id: String { title }
    }

    private var visibleProjectIDs: Set<ProjectID> {
        appModel.canUseProjects ? Set(menuDirectories.projects.map(\.id)) : []
    }

    /// Pinned conversations feed the unified Pinned section the view renders
    /// alongside the pinned model/agent chips; dated buckets follow.
    private var pinnedConversations: [LibreChatDomain.Conversation] {
        model.sidebarConversations(pinned: true, visibleProjects: visibleProjectIDs)
    }

    /// The catalog option matching a conversation's routing, so sidebar rows
    /// can show the agent's or spec's own avatar (web parity with `Convo`).
    /// Plain model rows fall back to their endpoint brand mark inside the row.
    func sidebarIconOption(for conversation: LibreChatDomain.Conversation) -> ChatTargetOption? {
        guard let target = conversation.target else { return nil }
        return model.availableTargets.first { option in
            if let agentID = target.agentID, option.target.agentID == agentID { return true }
            if let spec = target.spec, !spec.isEmpty, option.target.spec == spec { return true }
            return false
        }
    }

    private var conversationSections: [ConversationSection] {
        var sections: [ConversationSection] = []
        for conversation in model.sidebarConversations(pinned: false, visibleProjects: visibleProjectIDs) {
            let title = sidebarSectionTitle(for: conversation.updatedAt)
            if var last = sections.last, last.title == title {
                last.conversations.append(conversation)
                sections[sections.count - 1] = last
            } else {
                sections.append(ConversationSection(title: title, conversations: [conversation]))
            }
        }
        return sections
    }

    private func sidebarSectionTitle(for date: Date?) -> String {
        guard let date else { return "Earlier" }
        let calendar = Calendar.current
        if calendar.isDateInToday(date) { return "Today" }
        if calendar.isDateInYesterday(date) { return "Yesterday" }
        let days = calendar.dateComponents(
            [.day],
            from: calendar.startOfDay(for: date),
            to: calendar.startOfDay(for: Date())
        ).day ?? .max
        if days < 7 { return "Previous 7 Days" }
        if days < 30 { return "Previous 30 Days" }
        let formatter = DateFormatter()
        formatter.setLocalizedDateFormatFromTemplate("MMMMyyyy")
        return formatter.string(from: date)
    }

    @ViewBuilder
    private var stateContent: some View {
        switch model.state {
        case .idle where model.draftCanvases.isEmpty, .loading where model.draftCanvases.isEmpty:
            SkeletonListView(count: 10, rowHeight: 38, accessibilityLabel: "Loading conversations")
        case let .failed(message) where model.conversations.isEmpty && model.draftCanvases.isEmpty:
            ContentUnavailableView {
                Label("Couldn’t load chats", systemImage: "wifi.exclamationmark")
            } description: {
                Text(message)
            } actions: {
                Button("Try again") {
                    Task { await model.reload() }
                }
                .buttonStyle(.main)
            }
        default:
            conversationList
        }
    }

    /// A header scrolls along with its rows, on the same ground as the list.
    /// The label sits slightly further left than conversation rows to build
    /// the visual hierarchy.
    private func sectionHeader(_ title: String) -> some View {
        Text(title)
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.leading, 8)
            .padding(.top, 6)
            .padding(.bottom, 2)
            .listSectionSeparator(.hidden)
            .accessibilityAddTraits(.isHeader)
    }

    private var conversationList: some View {
        List {
            // A search says so itself.
            if appModel.isOffline, !searchModel.isActive {
                Label("No connection. You can read saved chats.", systemImage: "wifi.slash")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .listRowBackground(Color.clear)
            } else if case .failed = model.state, !searchModel.isActive {
                ConversationListNotice(
                    text: "Couldn’t refresh. Showing saved chats.",
                    systemImage: "exclamationmark.triangle",
                    retryIdentifier: "refresh-chats"
                ) { Task { await model.reload() } }
                .disabled(model.isRefreshing)
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
            } else if model.isShowingCache, model.isRefreshing, !searchModel.isActive {
                Label("Refreshing saved chats…", systemImage: "arrow.triangle.2.circlepath")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .listRowBackground(Color.clear)
            }
            if searchModel.isActive {
                searchResults
            } else if model.showsEmptyList {
                VStack(spacing: 14) {
                    Image("LogoMark")
                        .resizable()
                        .interpolation(.high)
                        .frame(width: 64, height: 64)
                        .accessibilityHidden(true)
                    ContentUnavailableView(
                        "No conversations yet",
                        systemImage: "plus.bubble",
                        description: Text("Start a chat with any model or agent on this server.")
                    )
                }
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
            } else {
                if !model.draftCanvases.isEmpty {
                    Section {
                        sectionHeader("Drafts")
                    }
                    .listSectionSeparator(.hidden)

                    Section {
                        ForEach(model.draftCanvases) { canvas in
                            draftCanvasRow(canvas)
                        }
                    }
                }

                projectsSection

                if !model.favoriteOptions.isEmpty || !pinnedConversations.isEmpty {
                    Section {
                        sectionHeader("Pinned")
                    }
                    .listSectionSeparator(.hidden)

                    Section {
                        if !model.favoriteOptions.isEmpty {
                            favoriteChipsRow
                                .listRowInsets(EdgeInsets(top: 2, leading: 12, bottom: 6, trailing: 12))
                                .listRowSeparator(.hidden)
                        }
                        ForEach(pinnedConversations) { conversation in
                            pinnedConversationRow(conversation)
                        }
                        // Long-press and drag reorders, stored as the web's
                        // shared pinned order.
                        .onMove { source, destination in
                            let visible = pinnedConversations
                            Task { await model.movePinnedConversations(visible, from: source, to: destination) }
                        }
                    }
                    }

                    ForEach(conversationSections) { section in
                        Section {
                            sectionHeader(section.title)
                        }
                        .listSectionSeparator(.hidden)

                        Section {
                            ForEach(section.conversations) { conversation in
                                datedConversationRow(conversation)
                            }
                        }
                    }
                }

                if model.isLoadingMore {
                    HStack {
                        Spacer()
                        ProgressView()
                            .accessibilityLabel("Loading more chats")
                        Spacer()
                    }
                    .listRowSeparator(.hidden)
                }
            }
        .listStyle(.plain)
        .listSectionSpacing(.compact)
        .refreshable {
            await model.reload()
        }
        .task(id: menuDirectoryLoadKey) {
            await menuDirectories.load(
                repository: appModel.repository,
                isOffline: appModel.isOffline,
                canUseBookmarks: appModel.canUseBookmarks,
                canUseProjects: appModel.canUseProjects,
                onUnauthorized: appModel.expireSessionCallback()
            )
        }
        .safeAreaInset(edge: .bottom) {
            if let message = model.paginationError {
                Label(message, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .adaptiveGlass(in: Capsule())
                    .padding()
            }
        }
    }

    /// A clearly-local row for a New Chat that carries unsent content (draft
    /// text or attachments). Selecting it restores the composer state; the
    /// row disappears and the real conversation takes its place the moment
    /// the server assigns an identity on first send.
    private func draftCanvasRow(_ canvas: LibreChatDomain.Conversation) -> some View {
        Button {
            selectConversation(canvas.id)
        } label: {
            HStack(spacing: 10) {
                Image(systemName: "pencil.line")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .frame(width: 26, height: 26)
                    .background(.fill.quaternary, in: Circle())
                VStack(alignment: .leading, spacing: 2) {
                    Text(canvas.title)
                        .font(.callout)
                        .lineLimit(1)
                    Text("Draft, not sent yet")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .padding(.horizontal, 10)
            .padding(.vertical, 3)
            .background(
                selectedConversationID == canvas.id
                    ? Color.primary.opacity(0.09)
                    : Color.clear,
                in: RoundedRectangle(cornerRadius: 18, style: .continuous)
            )
        }
        .buttonStyle(.plain)
        .contentShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .accessibilityIdentifier("conversation-\(canvas.id.rawValue)")
        .accessibilityLabel("\(canvas.title), draft")
        .accessibilityHint("Restores this unsent draft.")
        .accessibilityAddTraits(selectedConversationID == canvas.id ? .isSelected : [])
        .listRowInsets(EdgeInsets(top: 1, leading: 14, bottom: 1, trailing: 8))
        .listRowSeparator(.hidden)
        .listRowBackground(Color.clear)
        .contextMenu {
            Button(role: .destructive) {
                conversationToDelete = canvas
            } label: {
                Label("Delete draft", systemImage: "trash")
            }
        }
        .modifier(rowSwipes(for: canvas))
    }

    private func rowSwipes(for conversation: LibreChatDomain.Conversation) -> ConversationSwipeActions {
        ConversationSwipeActions(conversation: conversation, isOffline: appModel.isOffline, model: model) {
            conversationToDelete = conversation
        }
    }

    private func datedConversationRow(_ conversation: LibreChatDomain.Conversation) -> some View {
        Button {
            selectConversation(conversation.id)
        } label: {
            ConversationRow(
                conversation: conversation,
                targetOption: sidebarIconOption(for: conversation),
                pullRequest: pullRequestMarks.marks[conversation.id]
            )
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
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
        .listRowBackground(Color.clear)
        .task {
            await model.loadMoreIfNeeded(after: conversation)
        }
        .contextMenu {
            conversationActions(for: conversation)
        }
        .modifier(rowSwipes(for: conversation))
        .disabled(model.activeOperationID == conversation.id)
    }

    @ViewBuilder
    private func pinnedConversationRow(_ conversation: LibreChatDomain.Conversation) -> some View {
        Button {
            selectConversation(conversation.id)
        } label: {
            ConversationRow(
                conversation: conversation,
                targetOption: sidebarIconOption(for: conversation),
                pullRequest: pullRequestMarks.marks[conversation.id]
            )
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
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
        .listRowBackground(Color.clear)
        .contextMenu {
            conversationActions(for: conversation)
        }
        .modifier(rowSwipes(for: conversation))
        .disabled(model.activeOperationID == conversation.id)
    }

    /// LibreChat-style pinned targets above the chat list: one chip per
    /// pinned model, agent, or spec; tap starts a chat, long-press unpins.
    private var favoriteChipsRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(model.favoriteOptions) { option in
                    Button {
                        Task { await startChat(fromList: option) }
                    } label: {
                        HStack(spacing: 6) {
                            EndpointBrandIcon(
                                endpoint: option.target.endpoint,
                                model: option.target.model,
                                iconURL: option.iconURL,
                                iconEndpoint: option.iconEndpoint,
                                size: 20
                            )
                            .accessibilityHidden(true)
                            Text(option.label)
                                .font(.footnote.weight(.medium))
                                .lineLimit(1)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .background(.fill.quaternary, in: Capsule())
                        .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .contextMenu {
                        Button("Unpin", systemImage: "pin.slash") {
                            Task { await model.toggleFavorite(option) }
                        }
                    }
                    .accessibilityLabel("Pinned \(option.label)")
                    .accessibilityHint("Starts a new chat with this model or agent.")
                    .accessibilityAction(named: "Unpin") {
                        Task { await model.toggleFavorite(option) }
                    }
                    .accessibilityIdentifier("favorite-chip-\(option.id)")
                }
            }
            .padding(.vertical, 2)
        }
    }

    private func announcePaginationError(_ message: String?) {
        let isActive = scenePhase == .active
        guard let announcement = paginationErrorAnnouncement.announcement(
            for: message,
            isActive: isActive
        ) else { return }
        AccessibilityAnnouncement.post(announcement, isActive: isActive)
    }

    /// Starts a fresh chat from the list using the recent-target default.
    private func startNewChatFromList() async {
        guard !appModel.isOffline else { return }
        await model.loadTargets()
        guard let option = model.targetCatalog?.effectiveDefaultOption
            ?? model.targetCatalog?.options.first else { return }
        await startChat(fromList: option)
    }

    private func startChat(fromList option: ChatTargetOption) async {
        guard let canvas = await model.createConversation(title: "New Chat", target: option) else { return }
        selectConversation(canvas.id)
    }

    /// Menus cannot load content after presentation; the directories reload
    /// whenever the session, connectivity, or directory permissions change.
    private var menuDirectoryLoadKey: String {
        "\(appModel.repository == nil)-\(appModel.isOffline)-\(appModel.canUseBookmarks)-\(appModel.canUseProjects)"
    }
}

private struct PullRequestMarksKey: Hashable {
    let account: AccountID?
    let conversations: [ConversationID]
    let listedAt: Date?
    let isActive: Bool
}
