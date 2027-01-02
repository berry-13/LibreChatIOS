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
    nonisolated private static func isMultiFrame(at url: URL) -> Bool {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return false }
        return CGImageSourceGetCount(source) > 1
    }

    nonisolated private static func boundedDownsampledImage(
        at url: URL,
        limit: Int,
        maxPixel: Int
    ) throws -> UIImage {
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
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            throw CameraCaptureFailure.encodingFailed
        }
        return UIImage(cgImage: cgImage)
    }

    /// Copies the security-scoped file to a staging file in bounded chunks,
    /// abandoning the copy as soon as the ceiling is exceeded.
    nonisolated static func boundedStagedCopy(of url: URL, limit: Int) throws -> URL {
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

    /// Security-scoped files are materialized incrementally: providers can
    /// omit the size or grow the file after the metadata read, so nothing may
    /// buffer an unbounded file.
    nonisolated private static func pickedFile(at url: URL) async throws -> PickedAttachment {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let values = try url.resourceValues(forKeys: [.contentTypeKey, .nameKey, .fileSizeKey])
        if let fileSize = values.fileSize, fileSize > maximumPhotoImportBytes {
            throw ImportedFileTooLarge(limit: maximumPhotoImportBytes)
        }
        // A bounded copy on disk and a memory-mapped view of it keep very
        // large files out of RAM.
        let stagedCopy = try boundedStagedCopy(of: url, limit: maximumPhotoImportBytes)
        defer { try? FileManager.default.removeItem(at: stagedCopy) }
        return PickedAttachment(
            data: try Data(contentsOf: stagedCopy, options: [.mappedIfSafe]),
            filename: values.name ?? url.lastPathComponent,
            mimeType: values.contentType?.preferredMIMEType
        )
    }

    /// Photos can be enormous: load the copy on disk, bound its bytes, and
    /// decode through a pixel-limited source instead of the complete asset.
    nonisolated private static func pickedPhoto(_ item: PhotosPickerItem) async throws -> PickedAttachment {
        guard let asset = try await item.loadTransferable(type: PhotoAssetFile.self) else {
            throw PhotoNotLoaded()
        }
        defer { try? FileManager.default.removeItem(at: asset.url) }
        // Animated pictures keep their original bytes, so every frame
        // reaches the server.
        if isMultiFrame(at: asset.url) {
            return PickedAttachment(
                data: try boundedFileData(at: asset.url, limit: maximumPhotoImportBytes),
                filename: asset.url.lastPathComponent,
                mimeType: nil
            )
        }
        let image = try boundedDownsampledImage(at: asset.url, limit: maximumPhotoImportBytes, maxPixel: 4096)
        let photo = try CameraPhotoEncoder.encode(image)
        return PickedAttachment(
            data: photo.data,
            filename: photo.filename.replacingOccurrences(of: "camera-", with: "photo-"),
            mimeType: photo.mimeType
        )
    }

    private struct PhotoNotLoaded: LocalizedError {
        var errorDescription: String? { "That photo could not be loaded. Check your connection and try again." }
    }

    nonisolated private static func boundedFileData(at url: URL, limit: Int) throws -> Data {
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
    @State var photoItems: [PhotosPickerItem] = []
    @State var mcpAppEnvironment: MCPAppEnvironment?
    @State var isImportingFile = false
    @State var sharePointContext: SharePointContext?
    @State var showingSharePoint = false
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
    @State var animatesBottomJump = false
    @State var chatTail = ChatTail()
    @State var barRoom = HeldBarRoom()
    @State private var isShowingShare = false
    @State private var pullRequests = ConversationPullRequestModel()
    @State private var isShowingPullRequest = false
    @State private var isShowingTrace = false
    @State var isShowingCodeWorkspace = false
    @State private var watchContext: EventContext?
    @State private var showingWatches = false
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
    @State var comparisonAllowed = false
    @State var isChoosingComparison = false
    @State var isShowingModelPicker = false
    @State var refocusesAfterModelPicker = false
    @State var turnFill = ChatTurnFill()
    @State var isShowingParameters = false
    @State var parameterTarget: ConversationTarget?
    @State var isPickingPhoto = false
    @State var isShowingRecentPhotos = false
    @State var picksFromAllPhotos = false
    @State var presetSheet: ChatPresetSheet?
    @State var promptLibraryPresentation: PromptLibraryPresentation?
    @State var skillPickerPresentation: SkillPickerPresentation?
    @State var dictationPresentation: VoiceDictationPresentation?
    @State var readAloudVoicePresentation: ReadAloudVoicePickerPresentation?
    @State var readAloudModel: MessageReadAloudModel
    @State private var errorAnnouncementState = AccessibilityAnnouncementState()
    @State private var toastAnnouncementState = AccessibilityAnnouncementState()
    @State var menuDirectories = ConversationMenuDirectories()
    @State var conversationToRename: LibreChatDomain.Conversation?
    @State private var renameTitle = ""
    @State var conversationToDelete: LibreChatDomain.Conversation?
    @Environment(\.dynamicTypeSize) var dynamicTypeSize
    @Environment(\.sceneActivity) var sceneActivity
    @Environment(\.verticalSizeClass) var verticalSizeClass
    @Environment(\.horizontalSizeClass) var horizontalSizeClass
    @FocusState var isComposerFocused: Bool
    /// What search found stays marked until the next message is sent.
    @State var found: FoundText?
    @State var foundPlace = FoundPlace()
    /// The message search has opened. It is the place itself where the words
    /// are not in its visible text.
    @State var foundMessageID: MessageID?
    /// Where somebody was reading, from the top of that message.
    @State var readFrom: CGFloat?
    @Environment(\.readingSpot) var readingSpot
    /// The chat stays covered until the place it opens at is there.
    @State var isGoingToFound = false
    /// Measuring a long chat holds up everything that moves.
    @State private var listHasSlidAway = ContinuousClock.now
    /// The place was not among the messages that could be loaded.
    @State private var hasMissedFound = false
    @State private var retriesFound = false
    /// The search whose missing marks have been explained.
    @State private var explainedSearch: UInt64?
    @State private var focusAttempt = 0
    @State private var showsNextMessage = false
    let serverBaseURL: URL
    let repository: LibreChatRepository
    let conversationListModel: ConversationListModel
    private let generationRecoverySignal: GenerationRecoverySignal?
    let messageFocusRequest: ConversationMessageFocusRequest?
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
    let refreshingPolicy: Bool
    /// When the server policy was last read, so a refresh reloads what depends on it.
    let serverPolicyRevision: @MainActor () -> Date?
    let isOffline: @MainActor () -> Bool
    let promptUserName: String?
    private let temporaryChatPolicy: TemporaryChatPolicy?
    let onUnauthorized: @MainActor () async -> Void
    let onConversationForked: @MainActor (LibreChatDomain.Conversation) -> Void
    private let onConversationDismissed: @MainActor (ConversationID) -> Void
    /// Nil where the list is beside the chat, with the system's own button.
    private let onOpenSidebar: (@MainActor () -> Void)?
    /// False on regular-width iPad when the split sidebar already displays its
    /// own New chat button, preventing duplicate square-and-pencil buttons.
    private let showsNewChatButton: Bool

    /// The unread reply this chat is showing: set only when the transcript
    /// has loaded and contains the reply the sidebar row names.
    /// Offline reads nil, so reconnecting changes the value and the reply
    /// read meanwhile is acknowledged then. Below the lock nobody reads.
    private var displayedUnseenReply: Date? {
        guard !isOffline(), scenePhase == .active, model.state == .loaded,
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
        refreshingPolicy: Bool = false,
        serverPolicyRevision: @escaping @MainActor () -> Date? = { nil },
        isOffline: @escaping @MainActor () -> Bool,
        promptUserName: String?,
        temporaryChatPolicy: TemporaryChatPolicy? = nil,
        compatibilityWarning: @escaping @MainActor () -> String?,
        onUnauthorized: @escaping @MainActor () async -> Void,
        onConversationForked: @escaping @MainActor (LibreChatDomain.Conversation) -> Void,
        onConversationDismissed: @escaping @MainActor (ConversationID) -> Void = { _ in },
        onOpenSidebar: (@MainActor () -> Void)? = nil,
        showsNewChatButton: Bool = true,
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
        self.refreshingPolicy = refreshingPolicy
        self.serverPolicyRevision = serverPolicyRevision
        self.isOffline = isOffline
        self.promptUserName = promptUserName
        self.onUnauthorized = onUnauthorized
        self.onConversationForked = onConversationForked
        self.onConversationDismissed = onConversationDismissed
        self.onOpenSidebar = onOpenSidebar
        self.showsNewChatButton = showsNewChatButton
        _model = State(initialValue: {
            let model = ChatModel(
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
            model.branchMemory = ViewedBranchMemory(defaults: .standard)
            return model
        }())
        _readAloudModel = State(initialValue: MessageReadAloudModel(
            profileID: profileID,
            accountID: accountID,
            repository: repository,
            onUnauthorized: onUnauthorized
        ))
    }

    var needsCompactComposer: Bool {
        verticalSizeClass == .compact || dynamicTypeSize.isAccessibilitySize
    }

    /// The message comes into sight first. Only then is there a place in it to
    /// go to, which matters when it is longer than the screen. Nil once the
    /// person has moved on: they stay where they are.
    @discardableResult
    private func show(
        _ request: ConversationMessageFocusRequest, using proxy: ScrollViewProxy, glides: Bool = false
    ) async -> ChatModel.SearchResultFocusOutcome? {
        func isWanted() -> Bool { !Task.isCancelled && scrollFollowController.isHoldingFocus(request.sequence) }
        guard isWanted() else { return nil }
        let outcome = model.focusSearchResult(request)
        guard case let .focused(messageID) = outcome else { return outcome }
        // Already there from the saved copy: the fresh messages only move it.
        let isBesideLine = readFrom != nil && foundMessageID == messageID && foundPlace.spot != nil
        foundMessageID = messageID
        readFrom = request.offset
        found = model.visibleMessages.first { $0.id == messageID }.flatMap { FoundText(request.words, in: $0) }
        if isGoingToFound { try? await Task.sleep(until: listHasSlidAway) } else { await Task.yield() }
        guard isWanted() else { return nil }
        // The list knows the last messages only as one row until it has drawn them.
        let isAtEnd = model.renderProjection.visibleEntries.firstIndex { $0.id == messageID }
            .map { $0 >= chatTail.start ?? .max } ?? false
        func goNear(_ anchor: UnitPoint) {
            if isAtEnd { proxy.scrollTo(ChatScrollAnchor.end, anchor: anchor) } else { proxy.scrollTo(messageID, anchor: anchor) }
        }
        // To its top: going to the middle of a message much taller than the
        // screen, before the list has measured it, freezes the app.
        if !isBesideLine {
            withAnimation(glides ? .easeInOut(duration: 0.25) : nil) { goNear(.top) }
        }
        // The list goes on correcting a long way while it measures the messages
        // it passes, so ask again until the place is there.
        var isThere = false
        var restsAtLine = 0
        var stuck = 0
        let nudge = isGoingToFound ? 3 : 8
        for round in 1...60 where !isThere {
            let before = foundPlace.spot
            if let before, stuck < 3 {
                let anchor = UnitPoint(x: 0.5, y: before.anchor)
                if found == nil {
                    proxy.scrollTo(messageID, anchor: anchor)
                } else {
                    proxy.scrollTo(ChatScrollAnchor.found, anchor: anchor)
                }
            } else if before != nil || round.isMultiple(of: nudge) {
                // A long jump can leave the list empty until it moves again, or
                // the place where it was before the jump.
                stuck = 0
                withAnimation(.linear(duration: 0.1)) {
                    goNear(round.isMultiple(of: nudge * 2) ? .top : .bottom)
                }
            }
            try? await Task.sleep(for: .milliseconds(50))
            guard isWanted() else { return nil }
            if let before, let now = foundPlace.spot {
                let rests = abs(now.position - before.position) < 0.01
                // Somewhere in sight is not yet where someone was reading.
                // The mark goes once this is over, so the last jump must be drawn.
                restsAtLine = rests && abs(now.position - now.anchor) < 0.01 ? restsAtLine + 1 : 0
                isThere = readFrom == nil ? now.isInSight && rests : restsAtLine >= 3 || rests && round >= 30
                stuck = now == before && !(0 ... 1).contains(now.position) ? stuck + 1 : 0
            }
        }
        return outcome
    }

    /// `isLast` once nothing more is being loaded: until then a message that is
    /// not there may still come.
    private func open(
        at request: ConversationMessageFocusRequest, using proxy: ScrollViewProxy,
        glides: Bool = false, isLast: Bool = false
    ) async {
        switch await show(request, using: proxy, glides: glides) {
        case .focused:
            uncover()
            if found == nil, !request.words.isEmpty, explainedSearch != request.sequence,
               let message = model.visibleMessages.first(where: { $0.id == request.messageID }) {
                explainedSearch = request.sequence
                model.transientNotice = request.words.reasonForNoMark(in: message)
            }
            guard isLast else { return }
            scrollFollowController.releaseFocus()
            guard request.offset == nil else { return forgetReadingPlace() }
            AccessibilityAnnouncement.post("Search result", isActive: sceneActivity.isActive)
        case nil:
            // Scrolled away before it was there: the rest of the way is gone.
            if request.offset != nil, scrollFollowController.hasLeftFocus(request.sequence) { forgetReadingPlace() }
        case .notLoaded where !isLast: break
        case let outcome?:
            hasMissedFound = outcome == .notLoaded
            goToBottom(using: proxy, animated: false)
            uncover()
            guard request.offset == nil else { return forgetReadingPlace() }
            AccessibilityAnnouncement.post("Search result unavailable", isActive: sceneActivity.isActive)
        }
    }

    private func forgetReadingPlace() {
        foundMessageID = nil
        readFrom = nil
        readingSpot?.isOnTheWay = false
    }

    private struct MessageFocusAttempt: Equatable {
        let request: ConversationMessageFocusRequest?
        let count: Int
    }

    private func uncover() {
        guard isGoingToFound else { return }
        withAnimation(.easeOut(duration: 0.15)) { isGoingToFound = false }
    }

    /// Loading again also goes to the place that was missing the first time.
    func loadAgain() {
        guard hasMissedFound, messageFocusRequest != nil else { return model.loadAgain() }
        retriesFound = true
        focusAttempt += 1
    }

    /// A message just written is shown, wherever the chat stands.
    func submitDraft() {
        let count = model.messages.count
        model.submitDraft()
        guard model.messages.count > count else { return }
        isGoingToFound = false
        showsNextMessage = true
        scrollFollowController.requestFollowBottom()
    }

    /// Also when the chat was opened a moment before and that load was cut off.
    private func load(onMessages: @escaping @MainActor () -> Void = {}) async {
        await model.loadIfNeeded(onMessages: onMessages)
        while model.isReloading, !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(50))
        }
        guard !Task.isCancelled else { return }
        if model.historyState == .cached { await model.reload() }
        await model.loadIfNeeded(onMessages: onMessages)
    }

    private var isWaitingForMessages: Bool {
        switch model.state {
        case .idle: !model.conversation.id.isLocalDraft
        case .loading: true
        default: isGoingToFound && !model.messages.isEmpty
        }
    }

    // Build 7 exhausted the main stack resolving the nested modifier type in
    // ChatView.body. Erase the type at fixed boundaries so each section's
    // metadata can be resolved independently, with state still owned here.
    private var chatSurface: some View {
        ScrollViewReader { proxy in
            chatStateContent(using: proxy)
            .environment(\.mcpAppEnvironment, mcpAppEnvironment)
            .task(id: mcpAppsPolicy()) { syncMCPAppEnvironment() }
            .overlay(alignment: .bottomTrailing) {
                // There is nothing to jump to on a blank canvas, and any
                // swipe there flips the follow controller, so the button
                // only exists once a thread exists.
                if !model.messages.isEmpty, isJumpToLatestVisible, !isGoingToFound {
                    Button {
                        goToBottom(using: proxy, animated: !reduceMotion)
                    } label: {
                        Image(systemName: "arrow.down")
                            .font(.body.weight(.semibold))
                            .dynamicTypeSize(...DynamicTypeSize.accessibility2)
                            .foregroundStyle(.primary)
                            .frame(width: 44, height: 44)
                            .contentShape(Circle())
                            .adaptiveGlass(in: Circle())
                    }
                    .buttonStyle(PressingScaleButtonStyle())
                    .accessibilityLabel("Jump to latest message")
                    .accessibilityIdentifier("jump-to-latest")
                    .padding(.trailing, 16)
                    .padding(.bottom, 12)
                    .staysAboveBar(barRoom)
                }
            }
            .onChange(of: model.renderProjection.lastVisiblePlainTextRevision) {
                guard scrollFollowController.shouldFollowContent else { return }
                // Streaming updates can arrive faster than a short animation can
                // settle. Moving immediately avoids competing with user scrolling.
                scrollToBottom(using: proxy, animated: false)
            }
            .task(id: model.messages.isEmpty) {
                guard !model.messages.isEmpty else { return }
                // Until the last messages are seen and the chat list has slid away.
                try? await Task.sleep(for: .milliseconds(400))
                guard !Task.isCancelled else { return }
                completeChat(using: proxy)
            }
            .onChange(of: model.renderProjection.visibleMessageCount) { old, new in
                guard showsNextMessage || scrollFollowController.shouldFollowContent else { return }
                if new > old { showsNextMessage = false }
                // A message just sent glides to the top; history that loads
                // appears in place.
                guard old > 0 else { return scrollToBottom(using: proxy, animated: false) }
                goToBottom(using: proxy, animated: model.isStreaming && new > old && !reduceMotion)
            }
            .onChange(of: model.isStreaming, initial: true) { _, isStreaming in
                if isStreaming {
                    // A reply that was already arriving leaves the chat where
                    // it opens.
                    if !scrollFollowController.state.isHoldingFocus {
                        found = nil
                        foundMessageID = nil
                    }
                    turnFill.isActive = model.runningComparison == nil
                } else if turnFill.isActive {
                    // The saved reply replaces the live one and the box may
                    // change height. Settle on the end once both are laid out.
                    Task {
                        try? await Task.sleep(for: .milliseconds(300))
                        guard scrollFollowController.shouldFollowContent, !model.isStreaming else { return }
                        scrollToBottom(using: proxy, animated: false)
                    }
                }
            }
            .onChange(of: model.generationSnapshot?.state.isTerminal) { _, isTerminal in
                if isTerminal == true {
                    if model.generationSnapshot?.state == .completed {
                        Haptics.impact(.soft)
                    }
                    // Nothing is read out below the app lock.
                    guard scenePhase == .active else { return }
                    UIAccessibility.post(notification: .announcement, argument: "LibreChat response complete")
                }
            }
            .onChange(of: model.errorMessage) { _, message in
                if message != nil { Haptics.error() }
                if let announcement = errorAnnouncementState.announcement(for: message, isActive: scenePhase == .active) {
                    UIAccessibility.post(notification: .announcement, argument: announcement)
                }
            }
            .onChange(of: model.transientNotice) { _, message in
                if let announcement = toastAnnouncementState.announcement(for: message, isActive: scenePhase == .active) {
                    UIAccessibility.post(notification: .announcement, argument: announcement)
                }
            }
            .task(id: MessageFocusAttempt(request: messageFocusRequest, count: focusAttempt)) {
                guard let request = messageFocusRequest else {
                    // Initial positioning is owned by `.defaultScrollAnchor(.bottom)`
                    // on the scroll view: it lands on the bottom edge from the lazy
                    // list's estimates. A programmatic marker scroll here would
                    // materialize every row of a long conversation before drawing.
                    if isGoingToFound {
                        isGoingToFound = false
                        goToBottom(using: proxy, animated: false)
                    }
                    await load()
                    return
                }
                showWholeChat()
                // A chat that is already on screen glides there. Another one
                // opens there, from the saved copy if there is one.
                let hasLeft = scrollFollowController.hasLeftFocus(request.sequence)
                var needsReload = retriesFound || hasMissedFound && !hasLeft
                if case .failed = model.state { needsReload = true }
                retriesFound = false
                // Coming back from the camera is no new request.
                guard needsReload || !hasLeft else {
                    uncover()
                    await load()
                    return
                }
                hasMissedFound = false
                if needsReload || model.state != .loaded {
                    isGoingToFound = true
                    listHasSlidAway = .now + .milliseconds(onOpenSidebar == nil ? 0 : 350)
                }
                let glides = !isGoingToFound && !reduceMotion
                scrollFollowController.holdFocus(request.sequence)
                initialPositioningState.recordExplicitFocus()
                if needsReload { await model.reload() }
                await load {
                    Task { await open(at: request, using: proxy) }
                }
                guard !Task.isCancelled else { return }
                await open(at: request, using: proxy, glides: glides, isLast: true)
                if !Task.isCancelled { uncover() }
            }
        }
        // One sign for the whole wait, so it does not start over in between.
        .overlay {
            if isWaitingForMessages {
                ProgressView("Loading messages…")
                    .appearsLate()
            }
        }
        .onAppear {
            // The jump-to-latest button re-acts only when following flips;
            // frame-rate scroll telemetry never reaches the view's body.
            scrollFollowController.onFollowStateChanged = { following in
                readingSpot?.isAtTheEnd = following
                barRoom.keepsRoom(!following)
                guard isJumpToLatestVisible == following else { return }
                isJumpToLatestVisible = !following
            }
            // A chat that opens at a message can have left its end by now.
            isJumpToLatestVisible = !scrollFollowController.state.isFollowingBottom
            readingSpot?.isAtTheEnd = scrollFollowController.state.isFollowingBottom
            barRoom.keepsRoom(!scrollFollowController.state.isFollowingBottom)
            if messageFocusRequest?.offset == nil { readingSpot?.isOnTheWay = false }
        }
        .background(Color(uiColor: .systemBackground))
        .navigationTitle(model.messages.isEmpty ? "" : model.conversation.title)
        .navigationBarTitleDisplayMode(.inline)
        .readableTitleBar()
        .toolbar {
            if let onOpenSidebar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Chats", systemImage: "list.bullet", action: onOpenSidebar)
                        .accessibilityHint("Opens the conversation list.")
                        .accessibilityIdentifier("open-sidebar-button")
                }
            }
            if model.messages.isEmpty, model.conversation.id.isLocalDraft {
                ToolbarItem(placement: .topBarTrailing) {
                    let isTemporary = model.conversation.isTemporaryConversation
                    Button {
                        Task { await toggleTemporaryChat() }
                    } label: {
                        Label(
                            isTemporary ? "Disable temporary chat" : "Enable temporary chat",
                            systemImage: isTemporary ? "clock.fill" : "clock"
                        )
                    }
                    .disabled(isOffline() || temporaryChatPolicy?.isAvailable != true)
                    .accessibilityHint(
                        temporaryChatPolicy.map { temporaryChatExplanation($0) }
                            ?? "Starts a fresh chat that expires and is never saved to history."
                    )
                    .accessibilityIdentifier("temporary-chat-button")
                }
            }
            if showsNewChatButton && !model.conversation.id.isLocalDraft {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        Task { await startNewChatFromChat() }
                    } label: {
                        Image(systemName: "square.and.pencil")
                            // Theme-monochrome glyph, matching the hamburger
                            // and 3-dots instead of the system accent tint.
                            .foregroundStyle(.primary)
                    }
                    .disabled(isOffline())
                    .accessibilityLabel("New chat")
                    .accessibilityHint("Starts a fresh chat with the most recently used model or agent.")
                    .accessibilityIdentifier("chat-new-chat-button")
                }
            }
            if model.messages.isEmpty {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu("Chat options", systemImage: "ellipsis.circle") {
                        parametersButton
                        comparisonButton
                        Button("Presets", systemImage: "square.stack.3d.up") {
                            presetSheet = .picker
                        }
                        .disabled(isOffline() || !conversationListModel.canUsePresets)
                        .accessibilityIdentifier("preset-picker-button")
                    }
                    .accessibilityIdentifier("chat-options")
                }
            } else if !model.conversation.id.isLocalDraft {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu("Conversation actions", systemImage: "ellipsis.circle") {
                        parametersButton
                        comparisonButton
                        if conversationListModel.canUsePresets {
                            Button {
                                presetSheet = .picker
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
                        if let slack = model.conversation.slack {
                            Link(destination: slack.url) {
                                Label(slack.openTitle, systemImage: "number")
                            }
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
                        if watchContext != nil {
                            Button("Event watches", systemImage: "eye") { showingWatches = true }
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
        .sheet(isPresented: $isChoosingComparison) { comparisonPicker }
        .sheet(isPresented: $isShowingModelPicker, onDismiss: {
            // Picking a model is a step on the way to writing.
            if refocusesAfterModelPicker { isComposerFocused = true }
        }, content: { modelPicker })
        .overlay(alignment: .bottom) {
            // Transient notices (file-size rejections after compaction, …):
            // a self-dismissing toast capsule. These never become persistent
            // inline error strips with dismiss buttons.
            if let toastMessage = model.transientNotice {
                ChatTransientToast(message: toastMessage) {
                    model.transientNotice = nil
                }
                .staysAboveBar(barRoom)
                .task(id: toastMessage) {
                    let duration: Duration = UIAccessibility.isVoiceOverRunning ? .seconds(8) : .seconds(3.6)
                    try? await Task.sleep(for: duration)
                    guard !Task.isCancelled else { return }
                    model.transientNotice = nil
                }
                .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
            }
        }
        .bottomBar(holds: isJumpToLatestVisible && !model.messages.isEmpty, room: barRoom) {
            if isPlaygroundActive { playgroundBar } else { composer }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in
            // An answer is written in the page itself and has to stay in sight.
            if !isComposerFocused, model.generationSnapshot?.pendingInteraction != nil { barRoom.keepsRoom(false) }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardDidHideNotification)) { _ in
            barRoom.keepsRoom(!scrollFollowController.state.isFollowingBottom)
        }
    }

    private var conversationPresentations: some View {
        AnyView(chatSurface)
        .pictureViewer()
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
        .task(id: WatchAvailabilityKey(conversationID: model.conversation.id,
                                       revision: serverPolicyRevision(), refreshing: refreshingPolicy)) {
            showingWatches = false
            watchContext = nil
            guard !refreshingPolicy else { return }
            let context = await repository.eventContext
            if !Task.isCancelled { watchContext = context }
        }
        .sheet(isPresented: $showingWatches) {
            if let watchContext {
                EventWatches(repository: repository, context: watchContext,
                             conversation: model.conversation.id.rawValue, onUnauthorized: onUnauthorized)
                    .id(model.conversation.id)
            }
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
        .task(id: scenePhase) {
            guard scenePhase == .active else { return }
            let context = await repository.sharePointContext()
            if !Task.isCancelled { sharePointContext = context }
        }
        .sheet(isPresented: $showingSharePoint) {
            if let sharePointContext {
                SharePointPicker(context: sharePointContext, repository: repository, model: model)
            }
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
        .task(id: model.thinkingTarget) {
            let target = model.thinkingTarget
            parameterTarget = nil
            await model.loadThinkingSetting()
            if let target, await repository.offersChatParameters(for: target),
               !Task.isCancelled, target == model.thinkingTarget {
                parameterTarget = target
            }
        }
        .task(id: model.accountID) {
            let allowed = await repository.allowsComparison()
            if !Task.isCancelled { comparisonAllowed = allowed }
        }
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
                refresh: { await model.reload() },
                writeAgain: { model.insertPromptIntoDraft($0) }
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
                    if model.insertTranscriptionIntoDraft(transcript) {
                        isComposerFocused = true
                    }
                }
            )
        }
        .sheet(isPresented: $isShowingParameters) { parameterEditor }
        .sheet(item: $presetSheet) { presetPresentation($0) }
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
                    let picked = PickedAttachment(
                        data: photo.data, filename: photo.filename, mimeType: photo.mimeType
                    )
                    model.attachPicked([picked]) { $0 }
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
        .photosPicker(
            isPresented: $isPickingPhoto,
            selection: $photoItems,
            maxSelectionCount: 10,
            selectionBehavior: .ordered,
            matching: .images
        )
        .fileImporter(
            isPresented: $isImportingFile,
            allowedContentTypes: [.data, .image, .pdf, .plainText],
            allowsMultipleSelection: true
        ) { result in
            guard case let .success(urls) = result else { return }
            model.attachPicked(urls) { try await Self.pickedFile(at: $0) }
        }
        .onChange(of: photoItems) { _, items in
            guard !items.isEmpty else { return }
            photoItems = []
            model.attachPicked(items) { try await Self.pickedPhoto($0) }
        }
        .onChange(of: scenePhase) { _, phase in
            readAloudModel.isSceneActive = (phase == .active)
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
            readAloudModel.isSceneActive = (scenePhase == .active)
            conversationListModel.resetAcknowledgementAttempt(for: model.conversation.id)
            Task { await model.refreshServerQueuedTurns() }
        }
        .task(id: generationRecoverySignal?.sequence) {
            guard let generationRecoverySignal else { return }
            // A chat that is only now loading brings the newest messages anyway.
            let wasLoaded = model.historyState == .authoritative
            await model.loadIfNeeded()
            await model.applyForegroundGenerationRecovery(generationRecoverySignal)
            if wasLoaded { await model.showMessagesFromElsewhere() }
        }
        .task(id: generatedFilePreviewPollingViewID) {
            await model.synchronizeGeneratedFilePreviewPolling(isActive: scenePhase == .active)
        }
        .onDisappear {
            chatTail.settling?.cancel()
            model.suspendServerQueue()
            model.loadAgainTask?.cancel()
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

private struct WatchAvailabilityKey: Equatable {
    let conversationID: ConversationID
    let revision: Date?
    let refreshing: Bool
}

private struct TraceAvailabilityKey: Hashable {
    let conversationID: ConversationID
    let isStreaming: Bool
}
