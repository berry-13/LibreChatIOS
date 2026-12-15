import DesignKit
import LibreChatDomain
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers
import UIKit

struct ChatView: View {
    /// Hard ceiling for whole-file imports: server limits produce their own
    /// precise rejections, but nothing may materialize an unbounded file.
    static let maximumImportedFileBytes = maximumPhotoImportBytes

    /// Decodes a photo asset through a pixel-limited CGImageSource so huge
    /// ProRAW/panorama sources never allocate their full decompressed size.
    private static func isMultiFrame(at url: URL) -> Bool {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return false }
        return CGImageSourceGetCount(source) > 1
    }

    private static func boundedDownsampledImageData(
        at url: URL,
        limit: Int,
        maxPixel: Int
    ) throws -> Data {
        struct PhotoTooLarge: LocalizedError {
            let limit: Int
            var errorDescription: String? {
                "That photo is too large to attach (over \(limit / 1_048_576) MB)."
            }
        }
        let data = try boundedFileData(at: url, limit: limit)
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else {
            throw CameraCaptureFailure.encodingFailed
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
              let jpeg = UIImage(cgImage: cgImage).jpegData(compressionQuality: 0.92) else {
            throw CameraCaptureFailure.encodingFailed
        }
        return jpeg
    }

    /// Copies the security-scoped file to a staging file in bounded chunks,
    /// abandoning the copy as soon as the ceiling is exceeded.
    private static func boundedStagedCopy(of url: URL, limit: Int) throws -> URL {
        let staging = FileManager.default.temporaryDirectory
            .appending(path: "LibreChatImports", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        let destination = staging.appending(path: UUID().uuidString)
        try Data().write(to: destination)
        let source = try FileHandle(forReadingFrom: url)
        let output = try FileHandle(forWritingTo: destination)
        do {
            var written = 0
            while let chunk = try source.read(upToCount: 1_048_576), !chunk.isEmpty {
                try output.write(contentsOf: chunk)
                written += chunk.count
                if written > limit {
                    throw ImportedFileTooLarge(limit: limit)
                }
            }
            try output.close()
            try source.close()
        } catch {
            try? output.close()
            try? source.close()
            try? FileManager.default.removeItem(at: destination)
            throw error
        }
        return destination
    }

    /// Reads the security-scoped file in bounded chunks, abandoning the
    /// buffer as soon as the ceiling is exceeded.
    private struct ImportedFileTooLarge: LocalizedError {
        let limit: Int
        var errorDescription: String? {
            "That file is too large to attach (over \(limit / 1_048_576) MB)."
        }
    }

    private static func boundedFileData(at url: URL, limit: Int) throws -> Data {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var data = Data()
        data.reserveCapacity(1_048_576)
        while let chunk = try handle.read(upToCount: 1_048_576), !chunk.isEmpty {
            data.append(chunk)
            if data.count > limit {
                throw ImportedFileTooLarge(limit: limit)
            }
        }
        return data
    }

    @Environment(\.accessibilityReduceMotion) var reduceMotion
    @Environment(\.colorScheme) var colorScheme
    @Environment(\.scenePhase) var scenePhase
    @State var model: ChatModel
    @State var photoItem: PhotosPickerItem?
    @State var mcpAppEnvironment: MCPAppEnvironment?
    @State var isImportingFile = false
    @State var cameraPresentation: CameraCapturePresentation?
    @State var cameraAccessIssue: CameraCaptureAccessIssue?
    @State var scrollFollowController = ChatScrollFollowController()
    /// Flip-only mirror of the controller's follow state. The scroll
    /// telemetry itself updates at frame rate and must never be readable from
    /// `body`, or every frame of scrolling would re-evaluate this whole view
    /// (including the full history ForEach diff) and stutter long chats.
    @State private var isJumpToLatestVisible = false
    @State private var initialPositioningState = ChatInitialPositioningState()
    @State var scrollBottomJumpToken = 0
    /// Live height of the message viewport (composer and keyboard already
    /// excluded). The anchored dropdown cards read it to cap their fixed
    /// height to the space actually visible above the composer.
    @State var chatViewportHeight: CGFloat = 0
    @State private var isShowingShare = false
    @State private var pullRequests = ConversationPullRequestModel()
    @State private var isShowingPullRequest = false
    @State private var isShowingTrace = false
    @State var isShowingCodeWorkspace = false
    @State private var traceAvailable = false
    @State var isPlaygroundActive = false
    @State var playgroundCovered: Set<String> = []
    @State var playgroundInsertSelection: PlaygroundInsertSelection?
    @State var isShowingSession = false
    /// The running reply a compaction was queued for, so it is not queued twice.
    @State var queuedCompactionCreatedAt: Int64?
    @State var contextUsageSettings: ContextUsageSettings?
    @State var contextLimit: Int?
    @State var isShowingContextUsage = false
    @State var chatFilesSelection: ChatFilesSelection?
    @State var fileCatalogPresentation: FileCatalogPickerPresentation?
    @State var citationSelection: CitationSheetSelection?
    @State var artifactSelection: ArtifactWorkspaceSelection?
    @State var generatedFileSelection: GeneratedFileSheetSelection?
    @State var messageEditSelection: MessageTextEditSelection?
    @State var promptResubmitSelection: PromptResubmitSelection?
    @State var responseRegenerationSelection: ResponseRegenerationSelection?
    @State var generationSteerSelection: GenerationSteerSelection?
    @State var conversationForkSelection: ConversationForkSelection?
    @State var messageFeedbackSelection: MessageFeedbackSelection?
    @State private var pendingForkedConversation: LibreChatDomain.Conversation?
    @State var isShowingTargetDropdown = false
    @State var targetDropdownProvider: TargetProviderGroup?
    /// Snapshot taken when the dropdown opens so a background target refresh
    /// cannot rebuild the list mid-animation.
    @State var targetDropdownProviders: [TargetProviderGroup] = []
    @State var isShowingPresetDropdown = false
    @State var isShowingAttachmentMenu = false
    @State var isShowingSendActionsMenu = false
    /// Guards the button action from firing on release after the hold that
    /// opened the send-actions menu.
    @State var isHoldingForSendActions = false
    @Namespace private var targetDropdownGlassNamespace
    @State var presetCreationSelection: ChatPresetCreationSelection?
    @State var promptLibraryPresentation: PromptLibraryPresentation?
    @State var skillPickerPresentation: SkillPickerPresentation?
    @State var dictationPresentation: VoiceDictationPresentation?
    @State var readAloudVoicePresentation: ReadAloudVoicePickerPresentation?
    @State var readAloudModel: MessageReadAloudModel
    @State private var errorAnnouncementState = AccessibilityAnnouncementState()
    @State var menuDirectories = ConversationMenuDirectories()
    @State var conversationToRename: LibreChatDomain.Conversation?
    @State private var renameTitle = ""
    @State var conversationToDelete: LibreChatDomain.Conversation?
    @FocusState var isComposerFocused: Bool
    private let serverBaseURL: URL
    let repository: LibreChatRepository
    let conversationListModel: ConversationListModel
    private let generationRecoverySignal: GenerationRecoverySignal?
    private let messageFocusRequest: ConversationMessageFocusRequest?
    private let profileID: ServerProfileID
    private let accountID: AccountID
    private let canShare: @MainActor () -> Bool
    private let canSnapshotSharedFiles: @MainActor () -> Bool
    let canUsePrompts: @MainActor () -> Bool
    let canUseSkills: @MainActor () -> Bool
    let canUseVoiceDictation: @MainActor () -> Bool
    let canUseReadAloud: @MainActor () -> Bool
    let canUseBookmarks: @MainActor () -> Bool
    let canUseProjects: @MainActor () -> Bool
    let canUsePlayground: @MainActor () -> Bool
    let mcpAppsPolicy: @MainActor () -> MCPAppsPolicy?
    let compactionSupport: @MainActor () -> (idle: Bool, queued: Bool)
    /// When the server policy was last read, so a refresh reloads what depends on it.
    let serverPolicyRevision: @MainActor () -> Date?
    let isOffline: @MainActor () -> Bool
    let promptUserName: String?
    private let temporaryChatPolicy: TemporaryChatPolicy?
    let onUnauthorized: @MainActor () async -> Void
    let onConversationForked: @MainActor (LibreChatDomain.Conversation) -> Void
    private let onConversationDismissed: @MainActor (ConversationID) -> Void
    private let onOpenSidebar: @MainActor () -> Void

    /// The unread reply this chat is showing: set only when the transcript
    /// has loaded and contains the reply the sidebar row names.
    /// Offline reads nil, so reconnecting changes the value and the reply
    /// read meanwhile is acknowledged then.
    private var displayedUnseenReply: Date? {
        guard !isOffline(), model.state == .loaded,
              let row = conversationListModel.conversation(withID: model.conversation.id),
              row.isUnseen else { return nil }
        if let replyID = row.lastResponseMessageID,
           !model.visibleMessages.contains(where: { $0.id == replyID }) {
            return nil
        }
        return row.lastResponseAt
    }

    init(
        conversation: LibreChatDomain.Conversation,
        profileID: ServerProfileID,
        accountID: AccountID,
        serverBaseURL: URL,
        repository: LibreChatRepository,
        conversationListModel: ConversationListModel,
        uploadManager: UploadManager?,
        generationRecoverySignal: GenerationRecoverySignal?,
        messageFocusRequest: ConversationMessageFocusRequest?,
        canGenerate: @escaping @MainActor () -> Bool,
        canShare: @escaping @MainActor () -> Bool,
        canSnapshotSharedFiles: @escaping @MainActor () -> Bool,
        canUsePrompts: @escaping @MainActor () -> Bool,
        canUseSkills: @escaping @MainActor () -> Bool,
        canUseVoiceDictation: @escaping @MainActor () -> Bool,
        canUseReadAloud: @escaping @MainActor () -> Bool,
        canUseBookmarks: @escaping @MainActor () -> Bool = { false },
        canUseProjects: @escaping @MainActor () -> Bool = { false },
        canUsePlayground: @escaping @MainActor () -> Bool = { false },
        mcpAppsPolicy: @escaping @MainActor () -> MCPAppsPolicy? = { nil },
        compactionSupport: @escaping @MainActor () -> (idle: Bool, queued: Bool) = { (false, false) },
        serverPolicyRevision: @escaping @MainActor () -> Date? = { nil },
        isOffline: @escaping @MainActor () -> Bool,
        promptUserName: String?,
        temporaryChatPolicy: TemporaryChatPolicy? = nil,
        compatibilityWarning: @escaping @MainActor () -> String?,
        onUnauthorized: @escaping @MainActor () async -> Void,
        onConversationForked: @escaping @MainActor (LibreChatDomain.Conversation) -> Void,
        onConversationDismissed: @escaping @MainActor (ConversationID) -> Void = { _ in },
        onOpenSidebar: @escaping @MainActor () -> Void = {},
        onConversationIdentityChanged: @escaping @MainActor (ConversationID, LibreChatDomain.Conversation) -> Void
    ) {
        self.serverBaseURL = serverBaseURL
        self.repository = repository
        self.conversationListModel = conversationListModel
        self.generationRecoverySignal = generationRecoverySignal
        self.messageFocusRequest = messageFocusRequest
        self.profileID = profileID
        self.accountID = accountID
        self.temporaryChatPolicy = temporaryChatPolicy
        self.canShare = canShare
        self.canSnapshotSharedFiles = canSnapshotSharedFiles
        self.canUsePrompts = canUsePrompts
        self.canUseSkills = canUseSkills
        self.canUseVoiceDictation = canUseVoiceDictation
        self.canUseReadAloud = canUseReadAloud
        self.canUseBookmarks = canUseBookmarks
        self.canUseProjects = canUseProjects
        self.canUsePlayground = canUsePlayground
        self.mcpAppsPolicy = mcpAppsPolicy
        self.compactionSupport = compactionSupport
        self.serverPolicyRevision = serverPolicyRevision
        self.isOffline = isOffline
        self.promptUserName = promptUserName
        self.onUnauthorized = onUnauthorized
        self.onConversationForked = onConversationForked
        self.onConversationDismissed = onConversationDismissed
        self.onOpenSidebar = onOpenSidebar
        _model = State(
            initialValue: ChatModel(
                conversation: conversation,
                profileID: profileID,
                accountID: accountID,
                repository: repository,
                uploadManager: uploadManager,
                canGenerate: canGenerate,
                canUseSkills: canUseSkills,
                compatibilityWarning: compatibilityWarning,
                onUnauthorized: onUnauthorized,
                onConversationIdentityChanged: onConversationIdentityChanged
            )
        )
        _readAloudModel = State(initialValue: MessageReadAloudModel(
            profileID: profileID,
            accountID: accountID,
            repository: repository,
            onUnauthorized: onUnauthorized
        ))
    }

    // Build 7 exhausted the main stack resolving the nested modifier type in
    // ChatView.body. Erase the type at fixed boundaries so each section's
    // metadata can be resolved independently, with state still owned here.
    private var chatSurface: some View {
        ScrollViewReader { proxy in
            chatStateContent
            .environment(\.mcpAppEnvironment, mcpAppEnvironment)
            .task(id: mcpAppsPolicy()) { syncMCPAppEnvironment() }
            .overlay(alignment: .bottomTrailing) {
                // There is nothing to jump to on a blank canvas, and any
                // swipe there flips the follow controller, so the button
                // only exists once a thread exists.
                if !model.messages.isEmpty, isJumpToLatestVisible {
                    Button {
                        scrollToBottom(using: proxy, animated: !reduceMotion)
                    } label: {
                        Image(systemName: "arrow.down")
                            .font(.body.weight(.semibold))
                            .foregroundStyle(.primary)
                            .frame(width: 44, height: 44)
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .adaptiveInteractiveGlass(in: Circle())
                    .accessibilityLabel("Jump to latest message")
                    .accessibilityIdentifier("jump-to-latest")
                    .padding(.trailing, 16)
                    .padding(.bottom, 12)
                }
            }
            .onChange(of: model.renderProjection.lastVisiblePlainTextRevision) {
                guard scrollFollowController.shouldFollowContent else { return }
                // Streaming updates can arrive faster than a short animation can
                // settle. Moving immediately avoids competing with user scrolling.
                scrollToBottom(using: proxy, animated: false)
            }
            .onChange(of: model.renderProjection.visibleMessageCount) {
                guard scrollFollowController.shouldFollowContent else { return }
                scrollToBottom(using: proxy, animated: false)
            }
            .onChange(of: model.generationSnapshot?.state.isTerminal) { _, isTerminal in
                if isTerminal == true {
                    UIAccessibility.post(notification: .announcement, argument: "LibreChat response complete")
                }
            }
            .onChange(of: model.isStreaming) { _, streaming in
                if !streaming, isShowingSendActionsMenu {
                    closeSendActionsMenu()
                }
            }
            .onChange(of: model.draft) { _, newDraft in
                if newDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                   isShowingSendActionsMenu {
                    closeSendActionsMenu()
                }
            }
            .onChange(of: model.errorMessage) { _, message in
                if let announcement = errorAnnouncementState.announcement(for: message) {
                    UIAccessibility.post(notification: .announcement, argument: announcement)
                }
            }
            .task(id: messageFocusRequest) {
                if messageFocusRequest != nil {
                    scrollFollowController.suspendFollowing()
                }
                await model.loadIfNeeded()
                guard !Task.isCancelled else { return }

                if let messageFocusRequest {
                    initialPositioningState.recordExplicitFocus()
                    switch model.focusSearchResult(messageFocusRequest) {
                    case let .focused(messageID):
                        await Task.yield()
                        guard !Task.isCancelled else { return }
                        if reduceMotion {
                            proxy.scrollTo(messageID, anchor: .center)
                        } else {
                            withAnimation(.easeInOut(duration: 0.25)) {
                                proxy.scrollTo(messageID, anchor: .center)
                            }
                        }
                        if model.renderProjection.lastVisibleMessageID == messageID {
                            scrollFollowController.requestFollowBottom()
                        }
                        UIAccessibility.post(
                            notification: .announcement,
                            argument: "Search result"
                        )
                    case .unavailable:
                        scrollToBottom(using: proxy, animated: false)
                        UIAccessibility.post(
                            notification: .announcement,
                            argument: "Search result unavailable"
                        )
                    }
                    return
                }

                // Initial positioning is owned by `.defaultScrollAnchor(.bottom)`
                // on the scroll view: it lands on the bottom edge from the lazy
                // list's estimates. A programmatic marker scroll here would
                // materialize every row of a long conversation before drawing.
            }
        }
        .onAppear {
            // The jump-to-latest button re-acts only when following flips;
            // frame-rate scroll telemetry never reaches the view's body.
            scrollFollowController.onFollowStateChanged = { following in
                guard isJumpToLatestVisible == following else { return }
                isJumpToLatestVisible = !following
            }
        }
        .background(Color(uiColor: .systemBackground))
        // A blank canvas has no title, like ChatGPT's new-chat screen; the
        // wordmark is the header until the first message names the thread.
        .navigationTitle(model.messages.isEmpty ? "" : model.conversation.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .principal) {
                // ChatGPT-style model selector in the middle of the top bar
                // on every chat screen; the conversation title remains
                // available in the sidebar and for accessibility.
                    let executionPresentation = ComposerExecutionSummaryPresentation(
                        targetSpec: model.executionTargetSpec,
                        model: executionRoutesToNamedAgent ? nil : model.executionTargetModel,
                        selectedAgentOrAssistant: executionAgentOrAssistantLabel,
                        endpoint: model.executionTargetEndpoint,
                        attachmentCount: model.uploads.count,
                        attachmentState: model.executionAttachmentState,
                        serverHost: serverBaseURL.host,
                        executionCapabilities: model.executionCapabilities
                    )
                    Button {
                        // The trigger is a true toggle: tapping the pill while
                        // the dropdown is open closes it without refetching
                        // or reinitializing anything.
                        if isShowingTargetDropdown {
                            dismissDropdowns()
                            return
                        }
                        targetDropdownProviders = TargetProviderGroup.build(
                            from: conversationListModel.availableTargets
                        )
                        targetDropdownProvider = nil
                        withAnimation(.spring(response: 0.3, dampingFraction: 0.86)) {
                            isShowingPresetDropdown = false
                            isShowingTargetDropdown = true
                        }
                        // The cached catalog renders instantly; the network is
                        // only consulted when nothing usable has been loaded
                        // yet (first open, or a prior failure).
                        if conversationListModel.targetCatalog == nil {
                            Task {
                                await conversationListModel.loadTargets(forceRefresh: true)
                                refreshTargetDropdownSnapshot()
                            }
                        }
                    } label: {
                        HStack(spacing: 5) {
                            // The web header leads with the resolved brand
                            // mark, the spec's image, the agent's avatar, or
                            // the endpoint glyph, never a generic symbol.
                            EndpointBrandIcon(
                                endpoint: currentCanvasOption?.target.endpoint
                                    ?? model.conversation.target?.endpoint,
                                model: currentCanvasOption?.target.model
                                    ?? model.conversation.model,
                                iconURL: currentCanvasOption?.iconURL,
                                iconEndpoint: currentCanvasOption?.iconEndpoint,
                                size: 18
                            )
                            Text(executionPresentation.target)
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                            Image(systemName: "chevron.up.chevron.down")
                                .imageScale(.small)
                                .foregroundStyle(.secondary)
                                .accessibilityHidden(true)
                        }
                        .padding(.horizontal, 10)
                        .frame(minHeight: 30)
                        .adaptiveInteractiveGlass(in: Capsule())
                        .contentShape(Capsule())
                        .glassIdentity(
                            "target-dropdown",
                            in: targetDropdownGlassNamespace,
                            active: !isShowingTargetDropdown
                        )
                    }
                    .buttonStyle(.plain)
                    .disabled(!model.canStartNewChatWithAnotherTarget)
                    .accessibilityLabel("Message setup")
                    .accessibilityValue(executionPresentation.accessibilityValue)
                    .accessibilityHint(
                        model.targetSwitchDisabledReason
                            ?? "Opens the model and provider catalog. The current conversation stays unchanged."
                    )
                    .accessibilityIdentifier("execution-envelope")
            }
            ToolbarItem(placement: .topBarLeading) {
                Button(action: onOpenSidebar) {
                    Image(systemName: "sidebar.left")
                        .font(.system(size: 17, weight: .medium))
                        .foregroundStyle(.primary)
                        .frame(width: 34, height: 34)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Show conversations")
                .accessibilityHint("Opens the chat list sidebar.")
                .accessibilityIdentifier("open-sidebar-button")
            }
            if model.messages.isEmpty {
                // A fresh canvas owns the pre-send controls: presets define
                // its setup and the clock sets its privacy before anything is
                // sent. Both retire once the conversation exists.
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        withAnimation(.snappy(duration: 0.22)) {
                            // The dropdown cards and the preset card are
                            // mutually exclusive with each other and with the
                            // attachment menu.
                            isShowingTargetDropdown = false
                            isShowingAttachmentMenu = false
                            isShowingPresetDropdown = true
                        }
                        Task {
                            async let presets: Void = conversationListModel.loadPresets(forceRefresh: true)
                            async let targets: Void = conversationListModel.loadTargets()
                            _ = await (presets, targets)
                        }
                    } label: {
                        Image(systemName: "square.stack.3d.up")
                    }
                    .disabled(isOffline() || !conversationListModel.canUsePresets)
                    .accessibilityLabel("Presets")
                    .accessibilityHint("Applies a saved preset to a new chat, or saves the current setup.")
                    .accessibilityIdentifier("preset-picker-button")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    let isTemporary = model.conversation.isTemporaryConversation
                    Button {
                        Task { await toggleTemporaryChat() }
                    } label: {
                        Image(systemName: isTemporary ? "clock.arrow.circlepath" : "clock")
                            .foregroundStyle(isTemporary ? Color(uiColor: .systemBackground) : Color.primary)
                            .frame(width: 28, height: 28)
                            .background(
                                isTemporary ? Color.primary : Color.clear,
                                in: Circle()
                            )
                    }
                    .disabled(isOffline() || temporaryChatPolicy?.isAvailable != true)
                    .accessibilityLabel(isTemporary ? "Disable temporary chat" : "Enable temporary chat")
                    .accessibilityHint(
                        temporaryChatPolicy.map { temporaryChatExplanation($0) }
                            ?? "Starts a fresh chat that expires and is never saved to history."
                    )
                    .accessibilityIdentifier("temporary-chat-button")
                }
            } else if !model.conversation.id.isLocalDraft {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        Task { await startNewChatFromChat() }
                    } label: {
                        Image(systemName: "square.pencil")
                            // Theme-monochrome glyph, matching the hamburger
                            // and 3-dots instead of the system accent tint.
                            .foregroundStyle(.primary)
                    }
                    .disabled(isOffline())
                    .accessibilityLabel("New chat")
                    .accessibilityHint("Starts a fresh chat with the most recently used model or agent.")
                    .accessibilityIdentifier("chat-new-chat-button")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Menu("Conversation actions", systemImage: "ellipsis.circle") {
                        if conversationListModel.canUsePresets {
                            Button {
                                Task { await conversationListModel.loadPresets(forceRefresh: true) }
                                withAnimation(.spring(response: 0.3, dampingFraction: 0.86)) {
                                    isShowingTargetDropdown = false
                                    isShowingAttachmentMenu = false
                                    isShowingPresetDropdown = true
                                }
                            } label: {
                                Label("Presets", systemImage: "square.stack.3d.up")
                            }
                            .disabled(isOffline())
                            .accessibilityHint("Applies a saved preset to a new chat.")
                            .accessibilityIdentifier("preset-picker-button")
                            Divider()
                        }
                        if let pullRequest = pullRequests.pullRequest {
                            Button {
                                isShowingPullRequest = true
                            } label: {
                                Label(pullRequest.label, systemImage: "arrow.triangle.pull")
                            }
                            .accessibilityLabel(pullRequest.summary)
                            .accessibilityIdentifier("pull-request-menu-item")
                        }
                        if canShare() {
                            Button {
                                isShowingShare = true
                            } label: {
                                Label("Share", systemImage: "square.and.arrow.up")
                            }
                            .disabled(!model.canShareSelectedBranch)
                            .accessibilityHint("Creates or manages this conversation's shared link.")
                        }
                        if traceAvailable {
                            Button {
                                isShowingTrace = true
                            } label: {
                                Label("View trace", systemImage: "chart.bar.doc.horizontal")
                            }
                            .accessibilityHint("Shows the model calls and tools behind each response.")
                        }
                        conversationCommandSections
                    }
                    .accessibilityHint("Share, organize, archive, or delete this conversation.")
                    .accessibilityIdentifier("conversation-actions")
                }
            }
        }
        .overlay(alignment: .top) { dropdownLayer }
        .overlay(alignment: .bottomLeading) {
            if isShowingAttachmentMenu {
                attachmentMenuCard
                    .padding(.leading, 12)
                    // Anchored low: the card's bottom edge tucks just under
                    // the composer's control row so the + sits beneath the
                    // menu, while every row (prompts included) stays clear of
                    // the keyboard.
                    .padding(.bottom, 0)
                    .transition(
                        reduceMotion
                            ? .opacity
                            : .opacity.combined(with: .scale(scale: 0.92, anchor: .bottomLeading))
                    )
            }
        }
        .overlay(alignment: .bottomTrailing) {
            if isShowingSendActionsMenu {
                Rectangle()
                    .fill(Color.clear)
                    .contentShape(Rectangle())
                    .ignoresSafeArea()
                    .onTapGesture { closeSendActionsMenu() }
                    .accessibilityLabel("Close menu")

                sendActionsMenuCard
                    .padding(.trailing, 12)
                    .padding(.bottom, 0)
                    .transition(
                        reduceMotion
                            ? .opacity
                            : .opacity.combined(with: .scale(scale: 0.96, anchor: .bottomTrailing))
                    )
            }
        }
        .overlay(alignment: .bottom) {
            // Transient notices (file-size rejections after compaction, …):
            // a self-dismissing toast capsule. These never become persistent
            // inline error strips with dismiss buttons.
            if let toastMessage = model.transientNotice {
                ChatTransientToast(message: toastMessage) {
                    model.transientNotice = nil
                }
                .task {
                    try? await Task.sleep(for: .seconds(3.6))
                    guard !Task.isCancelled else { return }
                    model.transientNotice = nil
                }
                .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if isPlaygroundActive { playgroundBar } else { composer }
        }
    }

    private var conversationPresentations: some View {
        AnyView(chatSurface)
        .modifier(ChatRenameAndDeletePresentations(
            conversationToRename: $conversationToRename,
            renameTitle: $renameTitle,
            conversationToDelete: $conversationToDelete,
            rename: { conversation, title in
                Task { await conversationListModel.rename(conversation, title: title) }
            },
            delete: { conversation in
                Task {
                    await conversationListModel.delete(conversation)
                    onConversationDismissed(conversation.id)
                }
            }
        ))
        .task(id: conversationMenuLoadKey) {
            await menuDirectories.load(
                repository: repository,
                isOffline: isOffline(),
                canUseBookmarks: canUseBookmarks(),
                canUseProjects: canUseProjects(),
                onUnauthorized: onUnauthorized
            )
        }
        .task(id: PullRequestPollKey(
            conversation: model.conversation.id,
            isCode: model.conversation.isCodeConversation == true,
            isActive: scenePhase == .active
        )) {
            await pullRequests.poll(
                repository: repository,
                conversation: model.conversation,
                isActive: scenePhase == .active,
                onUnauthorized: onUnauthorized
            )
        }
        .sheet(isPresented: $isShowingPullRequest) {
            PullRequestSheet(model: pullRequests) {
                await pullRequests.refresh(
                    repository: repository,
                    conversationID: model.conversation.id,
                    onUnauthorized: onUnauthorized
                )
            }
        }
        // The web asks again whenever a response settles, so a trace that
        // arrives after the stream ends still unlocks the action.
        .task(id: TraceAvailabilityKey(conversationID: model.conversation.id, isStreaming: model.isStreaming)) {
            guard !model.isStreaming else { return }
            traceAvailable = await repository.traceAvailable(conversationID: model.conversation.id)
        }
        .sheet(isPresented: $isShowingTrace) {
            TraceViewer(
                repository: repository,
                conversationID: model.conversation.id,
                askedText: { [messages = model.messages] messageID in
                    guard let reply = messages.first(where: { $0.id.rawValue == messageID }),
                          let parent = messages.first(where: { $0.id == reply.parentMessageID }),
                          parent.author == .user else { return nil }
                    return parent.plainText
                },
                onUnauthorized: onUnauthorized
            )
        }
        .sheet(isPresented: $isShowingShare) {
            SharedLinkOwnerView(
                conversationID: model.conversation.id,
                targetMessageID: model.shareTargetMessageID,
                baseURL: serverBaseURL,
                repository: repository,
                supportsFileSnapshots: canSnapshotSharedFiles(),
                onUnauthorized: onUnauthorized,
                onForked: onConversationForked
            )
        }
        .sheet(item: $chatFilesSelection) { selection in
            ChatFilesSheet(
                conversationID: model.conversation.id,
                rows: selection.rows,
                repository: repository,
                onUnauthorized: onUnauthorized
            )
        }
        .sheet(item: $fileCatalogPresentation) { _ in
            FileCatalogPicker(repository: repository, onUnauthorized: onUnauthorized) { file in
                Task { await model.attachExisting(file) }
            }
        }
        .sheet(item: $playgroundInsertSelection) { selection in
            PlaygroundInsertSheet(
                conversationID: model.conversation.id,
                parentMessageID: selection.parentMessageID,
                selection: playgroundSelection,
                repository: repository,
                onUnauthorized: onUnauthorized,
                onSaved: { await playgroundInsertSaved() }
            )
        }
        .onChange(of: model.conversation.id) { isPlaygroundActive = false }
        .sheet(isPresented: $isShowingSession) {
            SessionActivitySheet(
                conversationID: model.conversation.id,
                repository: repository,
                onUnauthorized: onUnauthorized
            )
        }
    }

    private var messagePresentations: some View {
        AnyView(conversationPresentations)
        .task(id: model.thinkingTarget) { await model.loadThinkingSetting() }
        .task(id: model.codeApprovalKey) { await model.loadCodeApproval() }
        .task(id: model.codeStatusKey) { await model.loadCodeStatuses() }
        .sheet(isPresented: $isShowingCodeWorkspace) {
            CodeWorkspaceSheet(model: model)
                .presentationDetents([.medium, .large])
        }
        .sheet(item: $citationSelection) { selection in
            CitationSourceSheet(selection: selection)
        }
        .sheet(item: $readAloudVoicePresentation) { _ in
            ReadAloudVoiceSheet(model: readAloudModel)
        }
        .sheet(item: $skillPickerPresentation) { _ in
            SkillPickerSheet(
                model: model,
                initialSelection: model.selectedSkillNames
            )
        }
        .modifier(ArtifactWorkspacePresentationModifier(
            selection: $artifactSelection,
            mode: ArtifactWorkspacePresentationMode(
                isPhone: UIDevice.current.userInterfaceIdiom == .phone
            )
        ) { selection, showsCloseAction in
            ArtifactWorkspaceView(
                selection: selection,
                showsCloseAction: showsCloseAction,
                canEditNow: {
                    selection.conversationID == model.conversation.id
                        && model.canEditArtifacts(in: selection.artifact.identity.messageID)
                }
            ) { artifact, updatedContent in
                try await model.editArtifact(artifact, updatedContent: updatedContent)
            }
        })
        .sheet(item: $generatedFileSelection) { selection in
            generatedFileSheet(for: selection)
        }
        .sheet(item: $messageEditSelection) { selection in
            MessageTextEditSheet(
                selection: selection,
                save: { selection, text in
                    try await model.saveMessageEdit(selection, text: text)
                },
                refresh: { await model.reload() }
            )
        }
        .sheet(item: $messageFeedbackSelection) { selection in
            MessageFeedbackSheet(
                selection: selection,
                save: { selection, feedback in
                    try await model.updateMessageFeedback(selection, feedback: feedback)
                },
                refresh: { await model.reload() }
            )
        }
        .sheet(item: $promptResubmitSelection) { selection in
            PromptResubmitSheet(
                selection: selection,
                submit: { selection, text in
                    try await model.editPromptAndResubmit(selection, text: text)
                },
                refresh: { await model.reload() }
            )
        }
        .sheet(item: $responseRegenerationSelection) { selection in
            ResponseRegenerationSheet(
                selection: selection,
                submit: { selection in
                    try await model.regenerateResponse(selection)
                },
                refresh: { await model.reload() }
            )
        }
        .sheet(item: $generationSteerSelection) { selection in
            GenerationSteerSheet(
                selection: selection,
                submit: { selection, text, preempt in
                    try await model.submitSteer(selection, text: text, preempt: preempt)
                }
            )
        }
        .sheet(item: $conversationForkSelection, onDismiss: {
            guard let conversation = pendingForkedConversation else { return }
            pendingForkedConversation = nil
            onConversationForked(conversation)
        }) { selection in
            ConversationForkSheet(
                selection: selection,
                submit: { selection in
                    try await model.forkConversation(selection)
                },
                completed: { result in
                    pendingForkedConversation = result.conversation
                }
            )
        }
    }

    var body: some View {
        AnyView(messagePresentations)
        .sheet(item: $dictationPresentation) { _ in
            VoiceDictationSheet(
                profileID: profileID,
                accountID: accountID,
                serverHost: serverBaseURL.host ?? "",
                repository: repository,
                onUnauthorized: onUnauthorized,
                onTranscript: { transcript in
                    if model.insertPromptIntoDraft(transcript) {
                        isComposerFocused = true
                    }
                }
            )
        }
        .sheet(item: $presetCreationSelection) { selection in
            PresetCreationView(
                target: selection.target,
                save: { title, promptPrefix in
                    try await conversationListModel.createPreset(
                        title: title,
                        promptPrefix: promptPrefix,
                        reviewedTarget: selection.target
                    )
                },
                saved: { _ in
                    Task { await conversationListModel.loadPresets(forceRefresh: true) }
                },
                refreshAfterUnknown: {
                    Task { await conversationListModel.loadPresets(forceRefresh: true) }
                }
            )
        }
        .sheet(item: $promptLibraryPresentation) { _ in
            PromptLibraryView(
                repository: repository,
                userName: promptUserName,
                isOffline: isOffline,
                onUnauthorized: onUnauthorized,
                insert: { text in
                    if model.insertPromptIntoDraft(text) {
                        isComposerFocused = true
                    }
                }
            )
        }
        .fullScreenCover(item: $cameraPresentation) { _ in
            CameraCaptureSheet { result in
                switch result {
                case let .success(photo):
                    Task {
                        await model.attach(
                            data: photo.data,
                            filename: photo.filename,
                            mimeType: photo.mimeType
                        )
                    }
                case let .failure(error):
                    model.errorMessage = error.localizedDescription
                }
            }
        }
        .alert(item: $cameraAccessIssue) { issue in
            if issue.offersSettings {
                return Alert(
                    title: Text(issue.title),
                    message: Text(issue.message),
                    primaryButton: .default(Text("Open Settings")) {
                        openApplicationSettings()
                    },
                    secondaryButton: .cancel()
                )
            }
            return Alert(
                title: Text(issue.title),
                message: Text(issue.message),
                dismissButton: .default(Text("OK"))
            )
        }
        .fileImporter(isPresented: $isImportingFile, allowedContentTypes: [.data, .image, .pdf, .plainText]) { result in
            guard case let .success(url) = result else { return }
            Task {
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                do {
                    let values = try url.resourceValues(forKeys: [.contentTypeKey, .nameKey, .fileSizeKey])
                    // Security-scoped files are materialized incrementally:
                    // providers can omit fileSize or grow after the metadata
                    // read, so nothing may buffer an unbounded file.
                    if let fileSize = values.fileSize, fileSize > Self.maximumImportedFileBytes {
                        model.errorMessage = "That file is too large to attach (over \(Self.maximumImportedFileBytes / 1_048_576) MB)."
                        return
                    }
                    // Copy through bounded chunks into a file-backed
                    // staging copy and hand the uploader a memory-mapped
                    // view, so near-ceiling imports never buffer fully in
                    // RAM.
                    let stagedCopy = try Self.boundedStagedCopy(
                        of: url,
                        limit: Self.maximumImportedFileBytes
                    )
                    defer { try? FileManager.default.removeItem(at: stagedCopy) }
                    let data = try Data(
                        contentsOf: stagedCopy,
                        options: [.mappedIfSafe]
                    )
                    try await model.attach(
                        data: data,
                        filename: values.name ?? url.lastPathComponent,
                        mimeType: values.contentType?.preferredMIMEType
                    )
                } catch { model.errorMessage = error.userFacingMessage }
            }
        }
        .onChange(of: photoItem) { _, item in
            guard let item else { return }
            Task {
                do {
                    // Provider-backed assets can be enormous: load the
                    // file-backed copy, bound its bytes, and decode through
                    // a pixel-limited CGImageSource instead of
                    // materializing the complete asset as raw data.
                    guard let asset = try await item.loadTransferable(type: PhotoAssetFile.self) else { return }
                    defer { try? FileManager.default.removeItem(at: asset.url) }
                    // Animated (multi-frame) sources stage their original
                    // bounded bytes so UploadManager's multi-frame
                    // preservation path sees them intact.
                    if Self.isMultiFrame(at: asset.url) {
                        let data = try Self.boundedFileData(at: asset.url, limit: Self.maximumImportedFileBytes)
                        try await model.attach(
                            data: data,
                            filename: asset.url.lastPathComponent,
                            mimeType: nil
                        )
                        return
                    }
                    let data = try Self.boundedDownsampledImageData(
                        at: asset.url,
                        limit: Self.maximumImportedFileBytes,
                        maxPixel: 4096
                    )
                    guard let image = UIImage(data: data) else {
                        throw CameraCaptureFailure.encodingFailed
                    }
                    let photo = try CameraPhotoEncoder.encode(image)
                    await model.attach(
                        data: photo.data,
                        filename: photo.filename.replacingOccurrences(of: "camera-", with: "photo-"),
                        mimeType: photo.mimeType
                    )
                } catch { model.errorMessage = error.userFacingMessage }
                photoItem = nil
            }
        }
        .onChange(of: scenePhase) { _, phase in
            guard phase != .active else {
                Task { await model.refreshServerQueuedTurns() }
                return
            }
            model.suspendServerQueue()
            Task {
                await readAloudModel.applicationBecameInactive()
                await model.checkpointDraft()
            }
        }
        .onChange(of: readAloudSelectionIdentities) { _, identities in
            Task {
                await readAloudModel.reconcile(available: Set(identities))
            }
        }
        // The chat on screen is read, as on the web, but only once its
        // transcript has loaded and shows the reply being acknowledged.
        .onChange(of: displayedUnseenReply, initial: true) { _, reply in
            guard let reply else { return }
            Task { await conversationListModel.markSeen(model.conversation.id, reply: reply) }
        }
        .onAppear {
            conversationListModel.resetAcknowledgementAttempt(for: model.conversation.id)
            Task { await model.refreshServerQueuedTurns() }
        }
        .task(id: generationRecoverySignal?.sequence) {
            guard let generationRecoverySignal else { return }
            await model.loadIfNeeded()
            await model.applyForegroundGenerationRecovery(generationRecoverySignal)
        }
        .task(id: generatedFilePreviewPollingViewID) {
            await model.synchronizeGeneratedFilePreviewPolling(isActive: scenePhase == .active)
        }
        .onDisappear {
            model.suspendServerQueue()
            Task {
                await model.stopGeneratedFilePreviewPolling()
                await readAloudModel.stop()
                await model.checkpointDraft()
            }
        }
    }
}

extension ChatView {
    /// One App environment per chat and policy, so open views keep their
    /// budget while the chat is on screen.
    func syncMCPAppEnvironment() {
        guard let policy = mcpAppsPolicy() else {
            mcpAppEnvironment = nil
            return
        }
        guard mcpAppEnvironment?.policy != policy else { return }
        let model = model
        mcpAppEnvironment = MCPAppEnvironment(policy: policy, repository: repository) { text in
            model.sendAppMessage(text)
        }
    }
}

private struct PullRequestPollKey: Hashable {
    let conversation: ConversationID
    let isCode: Bool
    let isActive: Bool
}

private struct TraceAvailabilityKey: Hashable {
    let conversationID: ConversationID
    let isStreaming: Bool
}
