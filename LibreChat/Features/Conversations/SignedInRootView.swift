import LibreChatDomain
import SwiftUI
import UIKit

struct SignedInRootView: View {
    let appModel: AppModel

    @State private var model: ConversationListModel
    @State private var searchModel: SearchModel
    @State private var navigation = ConversationNavigationState()
    @State private var columnVisibility: NavigationSplitViewVisibility = .automatic
    @State private var isSidebarMeasuredVisible = false
    @State private var compactColumn: NavigationSplitViewColumn = .sidebar
    @State private var isSearchPresented = false
    @State private var isShowingSettings = false
    @State private var isPreparingLandingCanvas = false
    @State private var isShowingChats = false
    @State private var waitingForChatsDismissal = false

    @Binding private var pendingLink: UniversalChatLink?
    @State private var snapshotLink: UniversalChatLink?
    @State private var linkFailed = false
    @State private var listLoaded = false
    @State private var isTakingLong = false
    /// iOS keeps it for each window, and forgets it when the person closes the
    /// window or swipes the app away.
    @SceneStorage("reading-place") private var savedPlace: Data?
    @State private var readingSpot = ReadingSpot()
    @State private var hasReturned = false
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.sceneActivity) private var sceneActivity
    private let onReady: () -> Void

    /// `onReady` tells the launch screen that it can go.
    init(appModel: AppModel, pendingLink: Binding<UniversalChatLink?>, onReady: @escaping () -> Void) {
        _pendingLink = pendingLink
        self.onReady = onReady
        self.appModel = appModel
        guard let repository = appModel.repository else {
            preconditionFailure("A signed-in AppModel must expose an active repository.")
        }
        let list = ConversationListModel(
            repository: repository,
            presetRepository: repository,
            presetCreationRepository: repository,
            isOffline: { appModel.isOffline },
            presetsEnabled: { appModel.canUsePresets },
            onUnauthorized: appModel.expireSessionCallback(),
            draftCanvasProbe: { conversationID in
                // Local content check for the sidebar's draft rows: saved
                // composer text, else in-flight attachments.
                let text = await repository.draft(conversationID: conversationID)
                if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    return true
                }
                let uploads = await appModel.uploadManager?.pendingUploads(
                    conversationID: conversationID
                ) ?? []
                return !uploads.isEmpty
            },
            onDiscardUploads: { conversationID in
                await appModel.discardUploadsForConversation(conversationID)
            }
        )
        _model = State(initialValue: list)
        _searchModel = State(
            initialValue: SearchModel(
                repository: repository,
                isOffline: { appModel.isOffline },
                onUnauthorized: appModel.expireSessionCallback(),
                listedConversations: { list.listedConversations }
            )
        )
    }

    var body: some View {
        Group {
            if isPhone {
                phoneNavigation
            } else {
                tabletNavigation
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("signed-in-root")
        .environment(\.readingSpot, readingSpot)
        .sheet(isPresented: $isShowingSettings) {
            SettingsView(
                appModel: appModel,
                conversationListModel: model,
                openConversation: { conversation in
                    isShowingSettings = false
                    model.includeConversation(conversation)
                    if isPhone {
                        navigation.replaceCurrentChat(with: conversation.id, isPhone: true)
                        dropLink()
                        isShowingChats = false
                    } else {
                        navigation.select(conversation.id, isPhone: false)
                        dropLink()
                    }
                },
                includeConversation: { conversation in
                    model.includeConversation(conversation)
                }
            )
        }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { rememberPlace() }
        }
        // Sent once the app is back and the server was reached again.
        .onChange(of: appModel.generationRecoverySignal?.sequence) { _, sequence in
            guard sequence != nil else { return }
            Task { await model.refreshOnReturn() }
        }
        .onChange(of: navigation.selectedConversationID, initial: true) { _, id in model.openConversationID = id }
        .onChange(of: isReady, initial: true) { _, isReady in
            if isReady { onReady() }
        }
        .task {
            // New chats with unsent words are only on this device, so nothing has
            // to be loaded for them.
            if let server = appModel.selectedServer?.id, let account = appModel.user?.id {
                model.restoreUnsentCanvases(profileID: server, accountID: account)
                Task { await model.refreshDraftCanvases() }
            }
            if let place = placeToReturnTo, place.conversation.isLocalDraft {
                returnIfListed()
                hasReturned = true
                reconcileNavigation()
                await model.loadTargets(waitsForPinned: false)
            }
            if isPhone { await openLandingCanvasIfPossible() }
        }
        .task {
            await model.loadIfNeeded(onSaved: returnIfListed)
            await returnToOlderChat()
            reconcileNavigation()
            listLoaded = true
            await openLandingCanvasIfPossible()
        }
        .task {
            // On a slow network the saved chats are worth more than the logo.
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled else { return }
            isTakingLong = true
            onReady()
        }
        .task(id: listLoaded && !waitingForChatsDismissal ? pendingLink?.id : nil) {
            guard listLoaded, !waitingForChatsDismissal, let link = pendingLink else { return }
            if isShowingChats {
                waitingForChatsDismissal = true
                isShowingChats = false
            } else {
                await openLink(link)
            }
        }
        .sheet(item: $snapshotLink) { link in
            if case let .snapshot(id) = link.destination,
               let server = appModel.selectedServer, UniversalChatLink.matches(server.baseURL),
               let repository = appModel.repository {
                NavigationStack {
                    SharedSnapshotView(
                        shareID: id, baseURL: server.baseURL, repository: repository,
                        canFork: false, onUnauthorized: appModel.expireSessionCallback(),
                        onForked: { _ in }
                    )
                    .toolbar { Button("Close") { snapshotLink = nil } }
                }
                .id(link.id)
            }
        }
        .alert("Conversation unavailable", isPresented: $linkFailed) {
            Button("OK", role: .cancel) {}
        }
        .onChange(of: isOpeningLinkedChat) { _, isOpening in
            guard !isOpening else { return }
            Task {
                await openLandingCanvasIfPossible()
                // An open chat needs no landing, but its drawer shows drafts and pins.
                await model.loadTargets()
            }
        }
        .onChange(of: model.conversations.map(\.id)) { reconcileNavigation() }
        .onChange(of: Set(model.unsentCanvases.keys)) { reconcileNavigation() }
        .onChange(of: navigation.selectedConversationID) { _, selectedID in
            // Any navigation state that used to fall back to "choose a
            // conversation" (deleted or archived the open chat, returned with
            // no selection) mounts a fresh New Chat canvas instead.
            if selectedID == nil {
                Task { await openLandingCanvasIfPossible() }
            }
        }
    }

    private var phoneNavigation: some View {
        phoneChatLayer
            .modifier(ChatListDrawer(isOpen: $isShowingChats, onClosed: {
                waitingForChatsDismissal = false
            }) {
                NavigationStack {
                    ConversationListView(
                        model: model,
                        searchModel: searchModel,
                        appModel: appModel,
                        selectedConversationID: $navigation.selectedConversationID,
                        isSearchPresented: $isSearchPresented,
                        isShowingSettings: $isShowingSettings,
                        selectConversation: { id in
                            navigation.replaceCurrentChat(with: id, isPhone: true)
                            dropLink()
                            isShowingChats = false
                        },
                        selectMessage: { messageID, conversationID, words in
                            navigation.replaceCurrentChat(
                                withMessage: messageID,
                                in: conversationID,
                                words: words,
                                isPhone: true
                            )
                            dropLink()
                            isShowingChats = false
                        }
                    )
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Done") { isShowingChats = false }
                                .accessibilityIdentifier("close-chats")
                        }
                    }
                    .task { await model.refreshDraftCanvases() }
                }
                .accessibilityIdentifier("sidebar-panel")
            })
    }

    @ViewBuilder
    private var phoneChatLayer: some View {
        if let conversation = currentChatConversation,
           let repository = appModel.repository,
           let server = appModel.selectedServer,
           let user = appModel.user {
            phoneChatView(
                conversation: conversation,
                repository: repository,
                server: server,
                user: user
            )
        } else {
            // The moment between sign-in and the blank canvas (or the state
            // when no canvas can be created, e.g. offline). There is no
            // "choose a conversation" screen anywhere in the product — the
            // New Chat canvas is the default empty-chat state.
            NavigationStack {
                NewChatPreparingPlaceholder(
                    isPreparing: !isReady,
                    isTakingLong: isTakingLong,
                    isOffline: appModel.isOffline,
                    problem: modelProblem,
                    onOpenSidebar: { isShowingChats = true }
                )
                .opensChatListFromEdge()
            }
        }
    }

    private var currentChatConversation: LibreChatDomain.Conversation? {
        guard let id = navigation.selectedConversationID else { return nil }
        let resolved = navigation.resolvedConversationID(for: id)
        return model.conversation(withID: resolved)
    }

    private func phoneChatView(
        conversation: LibreChatDomain.Conversation,
        repository: LibreChatRepository,
        server: ServerProfile,
        user: UserAccount
    ) -> some View {
        NavigationStack {
            ChatView(
                conversation: conversation,
                profileID: server.id,
                accountID: user.id,
                serverBaseURL: server.baseURL,
                repository: repository,
                conversationListModel: model,
                uploadManager: appModel.uploadManager,
                generationRecoverySignal: appModel.generationRecoverySignal,
                messageFocusRequest: navigation.messageFocusRequest(for: conversation.id),
                canGenerate: { appModel.canGenerate },
                canShare: { appModel.canShareConversations },
                canSnapshotSharedFiles: { appModel.canSnapshotFilesInSharedLinks },
                canUsePrompts: { appModel.canUsePrompts },
                canUseSkills: { appModel.canUseSkills },
                canUseVoiceDictation: { appModel.canUseVoiceDictation },
                canUseReadAloud: { appModel.canUseReadAloud },
                canUseBookmarks: { appModel.canUseBookmarks },
                canUseProjects: { appModel.canUseProjects },
                canUsePlayground: { appModel.canUsePlayground },
                mcpAppsPolicy: { appModel.mcpAppsPolicy },
                compactionSupport: { appModel.compactionSupport },
                refreshingPolicy: appModel.isRefreshingServerPolicy,
                serverPolicyRevision: { appModel.compatibility?.capabilities.detectedAt },
                isOffline: { appModel.isOffline },
                promptUserName: appModel.user?.name,
                temporaryChatPolicy: appModel.temporaryChatPolicy,
                compatibilityWarning: { appModel.compatibilityWarning },
                onUnauthorized: appModel.expireSessionCallback(),
                onConversationForked: replaceCurrentChat,
                onConversationDismissed: dismissConversation,
                onOpenSidebar: { isShowingChats = true },
                onConversationIdentityChanged: updateConversationIdentity
            )
            // A genuine selection builds a fresh ChatModel for the newly
            // mounted page; the identity handoff that promotes a local
            // draft keeps its generation, preserving a streaming model.
            .id(navigation.detailPresentationGeneration)
            .transition(.opacity)
            .opensChatListFromEdge()
        }
    }

    private var tabletNavigation: some View {
        // Automatic can compare equal to detailOnly even with a visible
        // sidebar. Use the actual layout, never the requested visibility.
        let sidebarVisible = horizontalSizeClass == .compact
            ? compactColumn == .sidebar : isSidebarMeasuredVisible
        return NavigationSplitView(
            columnVisibility: $columnVisibility,
            preferredCompactColumn: $compactColumn
        ) {
            ConversationListView(
                model: model,
                searchModel: searchModel,
                appModel: appModel,
                selectedConversationID: $navigation.selectedConversationID,
                isSearchPresented: $isSearchPresented,
                isShowingSettings: $isShowingSettings,
                selectConversation: { id in
                    navigation.select(id, isPhone: false)
                    compactColumn = .detail
                    dropLink()
                },
                selectMessage: { messageID, conversationID, words in
                    navigation.selectMessage(
                        messageID,
                        in: conversationID,
                        words: words,
                        isPhone: false
                    )
                    compactColumn = .detail
                    dropLink()
                }
            )
            .onGeometryChange(for: Bool.self) { proxy in
                let frame = proxy.frame(in: .named("chat-split"))
                return frame.width > 1 && frame.maxX > 1 && frame.minX < (proxy.bounds(of: .named("chat-split"))?.width ?? .infinity)
            } action: { isVisible in
                isSidebarMeasuredVisible = isVisible
            }
            .onDisappear { isSidebarMeasuredVisible = false }
        } detail: {
            if let conversation = selectedConversation,
               let repository = appModel.repository,
               let server = appModel.selectedServer,
               let user = appModel.user {
                ChatView(
                    conversation: conversation,
                    profileID: server.id,
                    accountID: user.id,
                    serverBaseURL: server.baseURL,
                    repository: repository,
                    conversationListModel: model,
                    uploadManager: appModel.uploadManager,
                    generationRecoverySignal: appModel.generationRecoverySignal,
                    messageFocusRequest: navigation.messageFocusRequest(
                        for: conversation.id
                    ),
                    canGenerate: { appModel.canGenerate },
                    canShare: { appModel.canShareConversations },
                    canSnapshotSharedFiles: { appModel.canSnapshotFilesInSharedLinks },
                    canUsePrompts: { appModel.canUsePrompts },
                    canUseSkills: { appModel.canUseSkills },
                    canUseVoiceDictation: { appModel.canUseVoiceDictation },
                    canUseReadAloud: { appModel.canUseReadAloud },
                    canUseBookmarks: { appModel.canUseBookmarks },
                    canUseProjects: { appModel.canUseProjects },
                    canUsePlayground: { appModel.canUsePlayground },
                    mcpAppsPolicy: { appModel.mcpAppsPolicy },
                    compactionSupport: { appModel.compactionSupport },
                    refreshingPolicy: appModel.isRefreshingServerPolicy,
                    serverPolicyRevision: { appModel.compatibility?.capabilities.detectedAt },
                    isOffline: { appModel.isOffline },
                    promptUserName: appModel.user?.name,
                    temporaryChatPolicy: appModel.temporaryChatPolicy,
                    compatibilityWarning: { appModel.compatibilityWarning },
                    onUnauthorized: appModel.expireSessionCallback(),
                    onConversationForked: replaceCurrentChat,
                    onConversationDismissed: dismissConversation,
                    showsNewChatButton: ChatToolbarLayout.showsDetailNewChatButton(
                        isLocalDraft: conversation.id.isLocalDraft,
                        horizontalSizeClass: horizontalSizeClass,
                        sidebarVisible: sidebarVisible
                    ),
                    onConversationIdentityChanged: updateConversationIdentity
                )
                // Keep the presentation identity stable while a local draft is
                // promoted to its canonical server ID. A genuine row selection
                // advances this value and creates a fresh ChatModel.
                .id(navigation.detailPresentationGeneration)
            } else {
                // New Chat is the default detail state here too: an empty
                // account (or a still-hydrating one) shows the blank canvas
                // instead of a "choose a conversation" placeholder.
                NewChatPreparingPlaceholder(
                    isPreparing: !isReady,
                    isTakingLong: isTakingLong,
                    isOffline: appModel.isOffline,
                    problem: modelProblem,
                    onOpenSidebar: nil
                )
            }
        }
        .coordinateSpace(name: "chat-split")
        .focusedSceneValue(\.tabletNavigation, tabletKeys(sidebarVisible: sidebarVisible))
    }

    private func tabletKeys(sidebarVisible: Bool) -> TabletNavigationActions {
        TabletNavigationActions(
            newChat: {
                guard sceneActivity.allowsChatAction, !appModel.isOffline else { return }
                Task {
                    await model.loadTargets()
                    guard sceneActivity.allowsChatAction, !appModel.isOffline,
                          let option = model.targetCatalog?.effectiveDefaultOption ?? model.targetCatalog?.options.first,
                          let draft = await model.createConversation(
                            title: "New Chat", target: option,
                            projectID: sidebarVisible ? nil : selectedConversation?.projectID
                          ) else { return }
                    navigation.select(draft.id, isPhone: false)
                    compactColumn = .detail
                    dropLink()
                }
            },
            settings: {
                guard sceneActivity.allowsChatAction else { return }
                isShowingSettings = true
            },
            search: {
                guard sceneActivity.allowsChatAction else { return }
                columnVisibility = .all
                compactColumn = .sidebar
                isSearchPresented = true
            },
            toggleSidebar: {
                guard sceneActivity.allowsChatAction else { return }
                if horizontalSizeClass == .compact {
                    compactColumn = sidebarVisible ? .detail : .sidebar
                } else {
                    columnVisibility = ChatToolbarLayout.toggledSidebarVisibility(visible: sidebarVisible)
                }
            }
        )
    }

    private var selectedConversation: LibreChatDomain.Conversation? {
        guard let selectedConversationID = navigation.selectedConversationID else { return nil }
        let resolvedID = navigation.resolvedConversationID(for: selectedConversationID)
        return model.conversation(withID: resolvedID)
    }

    private var isPhone: Bool {
        UIDevice.current.userInterfaceIdiom == .phone
    }

    /// A chat is on screen, or there is a reason why none can be.
    private var isReady: Bool {
        currentChatConversation != nil || (listLoaded && !isPreparingLandingCanvas && !isOpeningLinkedChat)
    }

    private var isOpeningLinkedChat: Bool {
        guard let link = pendingLink, case .conversation = link.destination,
              let server = appModel.selectedServer else { return false }
        return UniversalChatLink.matches(server.baseURL)
    }

    /// A chat picked by hand wins over a linked one that is still on its way.
    private func dropLink() {
        if isOpeningLinkedChat { pendingLink = nil }
    }

    /// The chat that was open when iOS closed the app, until it is open again.
    private var placeToReturnTo: ReadingPlace? {
        guard !hasReturned, let savedPlace, !isOpeningLinkedChat,
              let place = try? JSONDecoder().decode(ReadingPlace.self, from: savedPlace),
              place.server == appModel.selectedServer?.id, place.account == appModel.user?.id else { return nil }
        return place
    }

    private func returnIfListed() {
        guard let place = placeToReturnTo, model.conversation(withID: place.conversation) != nil else { return }
        // Before the selection: from now on it is a chat like any other.
        hasReturned = true
        guard navigation.selectedConversationID == nil else { return }
        if let message = place.message {
            readingSpot.isOnTheWay = true
            navigation.replaceCurrentChat(
                withMessage: message, in: place.conversation, offset: place.offset, isPhone: isPhone
            )
        } else {
            navigation.select(place.conversation, isPhone: isPhone)
        }
    }

    /// The list only has the newest chats.
    private func returnToOlderChat() async {
        returnIfListed()
        if let place = placeToReturnTo, !place.conversation.isLocalDraft,
           let conversation = await olderConversation(place.conversation),
           placeToReturnTo == place {
            model.includeConversation(conversation)
            returnIfListed()
        }
        // A new chat is looked for by the task that loads the models.
        if placeToReturnTo?.conversation.isLocalDraft != true { hasReturned = true }
    }

    private func olderConversation(_ id: ConversationID) async -> LibreChatDomain.Conversation? {
        guard let repository = appModel.repository else { return nil }
        guard appModel.isOffline else { return try? await repository.conversation(id: id) }
        return try? await repository.cachedConversations(limit: 1_000)?.conversations.first { $0.id == id }
    }

    private func rememberPlace() {
        guard placeToReturnTo == nil else { return }
        guard let selected = navigation.selectedConversationID,
              let server = appModel.selectedServer?.id, let account = appModel.user?.id,
              let conversation = model.conversation(withID: navigation.resolvedConversationID(for: selected)),
              !conversation.isTemporaryConversation else {
            savedPlace = nil
            return
        }
        // Left again before the chat was where it had been.
        if readingSpot.isOnTheWay, let savedPlace,
           (try? JSONDecoder().decode(ReadingPlace.self, from: savedPlace))?.conversation == conversation.id { return }
        var place = ReadingPlace(server: server, account: account, conversation: conversation.id)
        if !readingSpot.isAtTheEnd {
            place.message = readingSpot.message
            place.offset = readingSpot.offset
        }
        savedPlace = try? JSONEncoder().encode(place)
    }

    private func reconcileNavigation() {
        guard placeToReturnTo == nil else { return }
        navigation.reconcile(
            availableConversationIDs: model.conversations.map(\.id),
            unsentConversationIDs: Set(model.unsentCanvases.keys),
            isPhone: isPhone
        )
    }

    private var modelProblem: String? {
        if let error = model.targetError { return error }
        guard model.targetCatalog?.options.isEmpty == true else { return nil }
        return "No models are available to your account. Ask the person who runs this server."
    }

    /// Mounts the blank new-chat canvas whenever navigation has no active
    /// conversation. The target catalog's first option already honors the
    /// account's recent-target preference, so no separate default selection
    /// is needed. Offline sign-ins stay on the read-only conversation list.
    private func openLandingCanvasIfPossible() async {
        // UI test fixtures drive explicit list-first flows; the auto canvas
        // would cover the rows they interact with.
        #if DEBUG
        if appModel.uiTestFixtureIsActive, UIPreviewServer.current == nil { return }
        #endif
        guard navigation.selectedConversationID == nil,
              placeToReturnTo == nil,
              !isPreparingLandingCanvas,
              !isOpeningLinkedChat,
              !appModel.isOffline else { return }
        isPreparingLandingCanvas = true
        defer { isPreparingLandingCanvas = false }
        // Pinned models are only needed once the model list opens.
        await model.loadTargets(waitsForPinned: false)
        // The catalog already resolves the persisted last-used target
        // (recent-option preference) into its effective default, so a fresh
        // canvas lands on the model or agent the user actually last chose —
        // created only after the catalog is loaded, so no other model is
        // ever briefly rendered.
        guard let defaultOption = model.targetCatalog?.effectiveDefaultOption
            ?? model.targetCatalog?.options.first else { return }
        guard let draft = await model.createConversation(
            title: "New Chat",
            target: defaultOption
        ) else { return }
        // Creation may race an explicit selection; never steal the page back.
        guard navigation.selectedConversationID == nil else { return }
        navigation.select(draft.id, isPhone: isPhone)
    }

    private func updateConversationIdentity(
        from previousID: ConversationID,
        to conversation: LibreChatDomain.Conversation
    ) {
        model.replaceConversation(id: previousID, with: conversation)
        navigation.replaceIdentity(from: previousID, with: conversation.id)
    }

    private func openLink(_ link: UniversalChatLink) async {
        guard let server = appModel.selectedServer, UniversalChatLink.matches(server.baseURL),
              let repository = appModel.repository else { return }
        let epoch = appModel.profileSelectionEpoch
        switch link.destination {
        case .snapshot:
            snapshotLink = link
        case let .conversation(id):
            snapshotLink = nil
            let expire = appModel.expireSessionCallback()
            let result: Result<LibreChatDomain.Conversation, Error>
            do {
                result = .success(try await repository.conversation(id: id))
            } catch {
                result = .failure(error)
            }
            guard !Task.isCancelled, pendingLink == link,
                  appModel.profileSelectionEpoch == epoch,
                  appModel.selectedServer?.id == server.id,
                  appModel.selectedServer?.accountIdentifier == server.accountIdentifier else { return }
            switch result {
            case let .success(conversation):
                replaceCurrentChat(with: conversation)
            case let .failure(error) where error.isUnauthorized:
                await expire()
                return
            case .failure:
                linkFailed = true
            }
        }
        pendingLink = nil
    }

    private func includeAndSelectConversation(_ conversation: LibreChatDomain.Conversation) {
        model.includeConversation(conversation)
        navigation.select(conversation.id, isPhone: isPhone)
    }

    /// Chats started from inside a chat replace the current chat page.
    private func replaceCurrentChat(with conversation: LibreChatDomain.Conversation) {
        model.includeConversation(conversation)
        navigation.replaceCurrentChat(with: conversation.id, isPhone: isPhone)
        dropLink()
    }

    /// Clears a conversation the chat screen just archived or deleted; the
    /// overlay falls back to the empty choose state (or the next canvas).
    private func dismissConversation(_ conversationID: ConversationID) {
        navigation.dismissConversation(conversationID)
    }
}

/// A lightweight navigation instruction for one exact server message. The
/// monotonically increasing sequence makes selecting the same search result
/// twice a fresh request without putting view instances into navigation state.
struct ConversationMessageFocusRequest: Equatable, Hashable, Sendable {
    let sequence: UInt64
    let conversationID: ConversationID
    let messageID: MessageID
    /// What was searched for, to open the message at that place.
    var words = SearchWords()
    /// Not found but read before: how much of the message was above the screen.
    var offset: CGFloat?
}

/// Navigation state is intentionally separate from the conversation cache.
/// A server can replace a local draft ID while its ChatModel is streaming; that
/// protocol identity change must not be mistaken for a user selecting a new row.
struct ConversationNavigationState: Equatable {
    var selectedConversationID: ConversationID?
    var phonePath: [ConversationID] = []
    private(set) var detailPresentationGeneration: UInt = 0
    private(set) var messageFocusRequest: ConversationMessageFocusRequest?
    private var conversationAliases: [ConversationID: ConversationID] = [:]
    private var messageFocusSequence: UInt64 = 0

    mutating func select(_ conversationID: ConversationID, isPhone: Bool) {
        messageFocusRequest = nil
        selectConversation(conversationID, isPhone: isPhone)
    }

    /// Selects a chat started from inside another chat. The app has exactly
    /// two pages on iPhone — list and one chat — so this replaces the current
    /// chat route instead of stacking another one.
    mutating func replaceCurrentChat(
        with conversationID: ConversationID,
        isPhone: Bool
    ) {
        messageFocusRequest = nil
        selectConversation(
            conversationID,
            isPhone: isPhone,
            replacingCurrentChat: true
        )
    }

    /// Search-result variant of the page replacement: the conversation page
    /// swaps in and focuses the matched message in one motion.
    mutating func replaceCurrentChat(
        withMessage messageID: MessageID,
        in conversationID: ConversationID,
        words: SearchWords = SearchWords(),
        offset: CGFloat? = nil,
        isPhone: Bool
    ) {
        messageFocusSequence &+= 1
        messageFocusRequest = ConversationMessageFocusRequest(
            sequence: messageFocusSequence,
            conversationID: conversationID,
            messageID: messageID,
            words: words,
            offset: offset
        )
        selectConversation(conversationID, isPhone: isPhone, replacingCurrentChat: true)
    }

    /// Removes a conversation from navigation after the chat screen archived
    /// or deleted it: pop its phone route(s) and fall the selection back to
    /// whatever remains beneath.
    mutating func dismissConversation(_ conversationID: ConversationID) {
        let resolvedTarget = resolvedConversationID(for: conversationID)
        let remainingPath = phonePath.filter {
            $0 != conversationID && resolvedConversationID(for: $0) != resolvedTarget
        }
        phonePath = remainingPath
        if let selected = selectedConversationID,
           selected == conversationID
               || resolvedConversationID(for: selected) == resolvedTarget {
            selectedConversationID = phonePath.last
            detailPresentationGeneration &+= 1
        }
    }

    mutating func selectMessage(
        _ messageID: MessageID,
        in conversationID: ConversationID,
        words: SearchWords = SearchWords(),
        isPhone: Bool
    ) {
        messageFocusSequence &+= 1
        messageFocusRequest = ConversationMessageFocusRequest(
            sequence: messageFocusSequence,
            conversationID: conversationID,
            messageID: messageID,
            words: words
        )
        selectConversation(conversationID, isPhone: isPhone)
    }

    private mutating func selectConversation(
        _ conversationID: ConversationID,
        isPhone: Bool,
        replacingCurrentChat: Bool = false
    ) {
        if conversationID.isLocalDraft {
            conversationAliases[conversationID] = nil
        }

        let previousResolvedID = selectedConversationID.map(resolvedConversationID(for:))
        if previousResolvedID != conversationID {
            detailPresentationGeneration &+= 1
        }
        selectedConversationID = conversationID

        guard isPhone else { return }
        if replacingCurrentChat, phonePath.count > 1 {
            // One chat page: swap the route in place rather than stacking.
            phonePath[phonePath.count - 1] = conversationID
            return
        }
        let lastResolvedID = phonePath.last.map(resolvedConversationID(for:))
        if lastResolvedID != conversationID {
            phonePath.append(conversationID)
        }
    }

    /// A new chat is in no server list, so a refreshed list must not close it.
    mutating func reconcile(
        availableConversationIDs: [ConversationID],
        unsentConversationIDs: Set<ConversationID> = [],
        isPhone: Bool
    ) {
        let availableIDs = unsentConversationIDs.union(availableConversationIDs)
        if let selectedConversationID {
            let resolvedID = resolvedConversationID(for: selectedConversationID)
            if availableIDs.contains(resolvedID) {
                self.selectedConversationID = resolvedID
                return
            }
        }

        guard !isPhone, let firstConversationID = availableConversationIDs.first else {
            selectedConversationID = nil
            messageFocusRequest = nil
            return
        }
        select(firstConversationID, isPhone: false)
    }

    mutating func replaceIdentity(from previousID: ConversationID, with canonicalID: ConversationID) {
        guard previousID != canonicalID else { return }
        conversationAliases[previousID] = canonicalID
        if selectedConversationID == previousID {
            selectedConversationID = canonicalID
        }
        if let focus = messageFocusRequest,
           focus.conversationID == previousID {
            messageFocusRequest = ConversationMessageFocusRequest(
                sequence: focus.sequence,
                conversationID: canonicalID,
                messageID: focus.messageID,
                words: focus.words,
                offset: focus.offset
            )
        }
    }

    func resolvedConversationID(for routeID: ConversationID) -> ConversationID {
        conversationAliases[routeID] ?? routeID
    }

    func messageFocusRequest(
        for routeID: ConversationID
    ) -> ConversationMessageFocusRequest? {
        guard let messageFocusRequest,
              resolvedConversationID(for: messageFocusRequest.conversationID)
                == resolvedConversationID(for: routeID) else { return nil }
        return messageFocusRequest
    }

    mutating func pruneAliases(keepingRoutes routes: [ConversationID]) {
        let liveRoutes = Set(routes)
        conversationAliases = conversationAliases.filter { liveRoutes.contains($0.key) }
    }
}


/// The quiet surface mounted while the blank New Chat canvas is being
/// prepared (or when none can be created — offline). There is deliberately no
/// "choose a conversation" screen anywhere in the product: this either
/// resolves into the New Chat canvas within a beat or explains the offline
/// limitation.
struct NewChatPreparingPlaceholder: View {
    let isPreparing: Bool
    let isTakingLong: Bool
    let isOffline: Bool
    /// Why no chat could be started while online.
    var problem: String? = nil
    /// nil on iPad, where the list is permanently visible beside the detail.
    var onOpenSidebar: (() -> Void)? = nil

    var body: some View {
        Group {
            if isPreparing {
                LaunchMark(fillsScreen: onOpenSidebar != nil) {
                    VStack(spacing: 14) {
                        LaunchDot()
                        if isTakingLong { chatsButton }
                    }
                }
                .appearsLate()
            } else {
                LaunchMark(fillsScreen: onOpenSidebar != nil) {
                    VStack(spacing: 14) {
                        if let reason = isOffline ? "Reconnect to LibreChat to start a new chat." : problem {
                            Text(reason)
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.center)
                        }
                        // The settled fallback keeps the drawer one tap away on
                        // phone (offline state, and the list-first UI-test
                        // fixtures that opt out of the auto canvas).
                        chatsButton
                    }
                }
            }
        }
        .background(Color(uiColor: .systemBackground))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("new-chat-preparing")
    }

    @ViewBuilder private var chatsButton: some View {
        if let onOpenSidebar {
            Button(action: onOpenSidebar) {
                Label("Chats", systemImage: "list.bullet")
            }
            .buttonStyle(.bordered)
            .accessibilityIdentifier("placeholder-open-sidebar")
        }
    }
}

enum ChatToolbarLayout {
    /// On regular-width iPad with the sidebar visible, the sidebar already
    /// displays `new-chat-button`, so the detail toolbar hides its duplicate
    /// until the sidebar collapses or the window narrows to compact width.
    static func showsDetailNewChatButton(
        isLocalDraft: Bool,
        horizontalSizeClass: UserInterfaceSizeClass?,
        sidebarVisible: Bool
    ) -> Bool {
        guard !isLocalDraft else { return false }
        return !(horizontalSizeClass == .regular && sidebarVisible)
    }

    static func toggledSidebarVisibility(visible: Bool) -> NavigationSplitViewVisibility {
        visible ? .detailOnly : .all
    }
}
