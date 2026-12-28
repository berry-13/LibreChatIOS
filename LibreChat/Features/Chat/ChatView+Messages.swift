import DesignKit
import LibreChatDomain
import SwiftUI

extension ChatView {
    private func branchAction(for message: ChatMessage) -> ((String) -> Void)? {
        guard model.canBranchResponse(message) else { return nil }
        return { agent in
            Task { await model.branchResponse(message, agentID: agent) }
        }
    }

    @ViewBuilder
    func chatStateContent(using proxy: ScrollViewProxy) -> some View {
        switch model.state {
        // A new chat has nothing to load, so it is there from the first moment.
        case .idle where model.conversation.id.isLocalDraft,
             .loaded where model.messages.isEmpty && model.generationSnapshot == nil:
            newChat
        case .idle, .loading:
            Color.clear
        case let .failed(message) where model.messages.isEmpty:
            ContentUnavailableView {
                Label("Couldn’t load messages", systemImage: "exclamationmark.bubble")
            } description: {
                Text(message)
            } actions: {
                Button("Try again") { loadAgain() }
                    .buttonStyle(.main)
            }
            .onAppear {
                guard scenePhase == .active else { return }
                Haptics.error()
                UIAccessibility.post(notification: .announcement, argument: "Couldn’t load messages. \(message)")
            }
        default:
            // Laid out behind the loading sign: only then is there a place to go to.
            messageList(using: proxy)
                .opacity(isGoingToFound ? 0 : 1)
                .allowsHitTesting(!isGoingToFound)
                .accessibilityHidden(isGoingToFound)
        }
    }

    var generatedFilePreviewPollingViewID: GeneratedFilePreviewPollingViewID {
        GeneratedFilePreviewPollingViewID(
            files: model.pendingGeneratedFilePreviewSignature,
            isActive: scenePhase == .active
        )
    }

    func generatedFileSheet(
        for selection: GeneratedFileSheetSelection
    ) -> some View {
        let currentFile = model.generatedFile(matching: selection.file.identity)
            ?? selection.file
        return GeneratedFileSheetView(
            selection: selection,
            currentFile: currentFile,
            refresh: { try await model.refreshGeneratedFile($0) },
            download: { try await model.downloadGeneratedFile($0) }
        )
    }

    private var newChat: some View {
        GeometryReader { viewport in
            ScrollView {
                VStack(spacing: 12) {
                    if model.isShowingCache {
                        Label("Showing saved messages", systemImage: "internaldrive")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    if model.conversation.isTemporaryConversation {
                        if isComposerFocused && needsCompactComposer {
                            Text("Temporary chat\nNo history. Auto-deletes.")
                                .font(.caption)
                        } else {
                            Text("Temporary chat")
                                .font(.title2.weight(.semibold))
                                .accessibilityAddTraits(.isHeader)
                            Text("This chat won't appear in your history and will be deleted automatically.")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                    } else {
                        if !isComposerFocused {
                            let option = currentCanvasOption
                            EndpointBrandIcon(
                                endpoint: option?.target.endpoint ?? model.conversation.target?.endpoint,
                                model: option?.target.model ?? model.conversation.model,
                                iconURL: option?.iconURL,
                                iconEndpoint: option?.iconEndpoint,
                                size: 44
                            )
                            .accessibilityHidden(true)
                        }
                        ViewThatFits(in: .horizontal) {
                            Text(LibreChatGreeting.resolved(userName: promptUserName))
                                .fixedSize()
                            Text(LibreChatGreeting.resolved(userName: nil))
                                .fixedSize()
                            Text("Hello")
                        }
                        .font(.title2.weight(.semibold))
                        .accessibilityAddTraits(.isHeader)
                    }
                }
                .multilineTextAlignment(.center)
                .padding()
                .frame(maxWidth: .infinity, minHeight: viewport.size.height)
                .contentShape(Rectangle())
                .onTapGesture { isComposerFocused = false }
            }
            .scrollBounceBehavior(.basedOnSize)
            .scrollDismissesKeyboard(.interactively)
        }
    }

    /// Names each reply only when the chat has replies from more than one
    /// model or agent. The name is always in the message's menu.
    private var showsReplyAuthors: Bool {
        // A reply still arriving has no final name yet.
        let entries = model.renderProjection.visibleEntries.dropLast(model.isStreaming ? 1 : 0)
        let authors = entries.lazy.map(\.message).filter {
            $0.author != .user && !$0.id.rawValue.hasPrefix("local-assistant-")
        }
        guard let first = authors.first?.author.displayName else { return false }
        return authors.contains { $0.author.displayName != first }
    }

    private func turnRole(of entry: MessageTree.BranchEntry) -> ChatTurnRow.Role {
        let entries = model.renderProjection.visibleEntries
        if entry.id == entries.last?.id { return entry.message.author == .user ? .other : .reply }
        return entries.count > 1 && entry.id == entries[entries.count - 2].id ? .prompt : .other
    }

    /// A resumed or server-queued reply already has the server's ID.
    private func isArriving(_ message: ChatMessage) -> Bool {
        model.isStreaming && message.id == model.optimisticAssistantID
    }

    private var hasEmptyStreamingReply: Bool {
        guard let last = model.renderProjection.visibleEntries.last?.message, isArriving(last) else { return false }
        return last.content.allSatisfy { $0 == .text("") }
    }

    private var shownActivity: GenerationSnapshot? {
        model.generationSnapshot.flatMap {
            GenerationActivityView.showsSomething(for: $0, replyShowsProgress: hasEmptyStreamingReply) ? $0 : nil
        }
    }

    private func messageRow(for entry: MessageTree.BranchEntry, showsAuthor: Bool) -> some View {
        VStack(spacing: 6) {
            MessageRow(
                message: entry.message,
                isStreaming: isArriving(entry.message),
                showsAuthor: showsAuthor,
                thinkingTimes: model.thinkingTimes,
                onCitationSelected: { citationSelection = $0 },
                onArtifactSelected: { artifactSelection = $0 },
                onGeneratedFileSelected: { generatedFileSelection = $0 },
                onBranch: branchAction(for: entry.message),
                isBranching: model.branchingMessageID == entry.message.id,
                messageEditSelections: model.editableMessageTextSelections(
                    for: entry.message.id
                ),
                onMessageEditSelected: { messageEditSelection = $0 },
                promptResubmitSelection: model.promptResubmitSelection(
                    for: entry.message.id
                ),
                onPromptResubmitSelected: { promptResubmitSelection = $0 },
                responseRegenerationSelection: model.responseRegenerationSelection(
                    for: entry.message.id
                ),
                onResponseRegenerationSelected: {
                    responseRegenerationSelection = $0
                },
                conversationForkSelection: model.conversationForkSelection(
                    for: entry.message.id
                ),
                onConversationForkSelected: {
                    conversationForkSelection = $0
                },
                positiveFeedbackSelection: model.messageFeedbackSelection(
                    for: entry.message.id,
                    suggestedRating: .thumbsUp
                ),
                negativeFeedbackSelection: model.messageFeedbackSelection(
                    for: entry.message.id,
                    suggestedRating: .thumbsDown
                ),
                onMessageFeedbackSelected: {
                    messageFeedbackSelection = $0
                },
                readAloudAction: readAloudAction(for: entry.message),
                onReadAloud: {
                    guard let selection = readAloudSelection(
                        for: entry.message
                    ) else { return }
                    Task { await readAloudModel.perform(selection) }
                },
                onChooseReadAloudVoice: {
                    readAloudVoicePresentation = ReadAloudVoicePickerPresentation()
                },
                allowsArtifactEditing: model.canEditArtifacts(
                    in: entry.message.id
                ),
                onPlaygroundInsert: playgroundInsertAction(for: entry.message)
            )
            .equatable()
            .environment(\.foundText, found?.messageID == entry.message.id ? found : nil)
            .environment(\.foundPlace, foundPlace)

            // With the buttons under the reply: before its end
            // there is nothing to compare yet.
            if entry.siblings.count > 1, !isArriving(entry.message) {
                BranchSiblingControl(entry: entry) { messageID in
                    scrollFollowController.releaseFocus()
                    model.selectSibling(messageID, under: entry.parent)
                }
            }
        }
        .remembersReading(of: entry.message.id, in: readingSpot)
        .modifier(ChatTurnRow(role: turnRole(of: entry), fill: turnFill))
        .background {
            if found == nil, foundMessageID == entry.message.id {
                Color.clear.isFoundPlace(foundPlace, share: 0, offset: readFrom)
            }
        }
        .id(entry.message.id)
    }

    private func messageList(using proxy: ScrollViewProxy) -> some View {
        let showsAuthor = showsReplyAuthors
        let entries = model.renderProjection.visibleEntries
        let tail = chatTail.start(of: entries.count, canMove: scrollFollowController.shouldFollowContent) {
            entries[$0].message.plainText.count
        }
        return ScrollView {
            // The lazy list only guesses the height of what it has not drawn. At the
            // end of the chat that guess could change with each measuring, for ever.
            VStack(spacing: 24) {
                if model.isShowingCache {
                    Label("Showing saved messages", systemImage: "internaldrive")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                if !model.renderProjection.isStructurallyValid {
                    ContentUnavailableView {
                        Label("Couldn’t show this chat", systemImage: "exclamationmark.triangle")
                    } description: {
                        Text("Some messages are missing or out of order.")
                    } actions: {
                        Button("Try again") { model.loadAgain() }
                            .buttonStyle(.main)
                    }
                    .padding(.top, 60)
                } else {
                    if tail > 0 {
                        LazyVStack(spacing: 24) {
                            ForEach(entries[..<tail]) { messageRow(for: $0, showsAuthor: showsAuthor) }
                        }
                    }
                    ForEach(entries[tail...]) { messageRow(for: $0, showsAuthor: showsAuthor) }
                }

                if let snapshot = shownActivity {
                    GenerationActivityView(
                        snapshot: snapshot,
                        replyShowsProgress: hasEmptyStreamingReply,
                        isResponding: model.isRespondingToInteraction
                    ) { toolResolutions, answer, batchAnswers in
                        model.respondToInteraction(
                            toolResolutions: toolResolutions,
                            answer: answer,
                            batchAnswers: batchAnswers
                        )
                    }
                    .equatable()
                    .id(ChatScrollAnchor.activity)
                }
            }
            .background(alignment: .bottom) {
                Color.clear.frame(height: 1).modifier(ChatBottomOffsetPreferenceEmitter())
            }
            // Asks each part for its height once. Otherwise the lazy list is measured
            // for the least and the most as well, and guesses anew each time.
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 16)
            .padding(.top, 18)
            .padding(.bottom, 37)
            .frame(maxWidth: 860)
            .frame(maxWidth: .infinity)
        }
        .accessibilityIdentifier("chat-view-\(model.conversation.id.rawValue)")
        .defaultScrollAnchor(.bottom)
        .modifier(ChatBottomEdgeJumpGate(token: scrollBottomJumpToken, animates: animatesBottomJump))
        .scrollDismissesKeyboard(.interactively)
        // Tapping the conversation body resigns the composer's focus. The
        // gesture is simultaneous, so buttons, links, text selection, message
        // actions, and scrolling all behave exactly as before, only the
        // keyboard closes. The composer and header live outside this scroll
        // view and are unaffected.
        .simultaneousGesture(
            TapGesture().onEnded {
                if isComposerFocused {
                    isComposerFocused = false
                }
            }
        )
        .modifier(ChatScrollInteractionModifier(
            began: { scrollFollowController.beginUserInteraction() },
            ended: { scrollFollowController.endUserInteraction() }
        ))
        .modifier(ChatScrollGeometryModifier { distanceFromBottom in
            scrollFollowController.updateDistanceFromBottom(distanceFromBottom)
        })
        .coordinateSpace(name: ChatScrollAnchor.coordinateSpace)
        .background {
            GeometryReader { geometry in
                Color.clear.preference(
                    key: ChatViewportHeightPreferenceKey.self,
                    value: geometry.size.height
                )
            }
        }
        .onPreferenceChange(ChatViewportHeightPreferenceKey.self) { height in
            scrollFollowController.updateViewportHeight(height)
        }
        .onGeometryChange(for: CGFloat.self) { proxy in
            proxy.size.height
        } action: { height in
            let isShorter = height < turnFill.viewportHeight
            turnFill.viewportHeight = height
            // The message box grew or the keyboard came: the end stays in sight.
            // Coming back to the app with the keyboard up, the first jump gets lost.
            guard isShorter, scrollFollowController.shouldFollowContent else { return }
            scrollToBottom(using: proxy, animated: false)
            settleAtTheEnd(using: proxy, after: .milliseconds(400))
        }
        .onPreferenceChange(ChatBottomOffsetPreferenceKey.self) { offset in
            if #unavailable(iOS 18.0) {
                scrollFollowController.updateBottomOffset(offset)
            }
        }
    }

    // MARK: - Read aloud

    private func readAloudSelection(for message: ChatMessage) -> ReadAloudSelection? {
        guard canUseReadAloud(), !isOffline() else { return nil }
        // The projector enforces the finished-assistant-prose boundary;
        // message.plainText would also send reasoning, code, and tool
        // output to the server's TTS provider.
        return readAloudModel.selection(for: message)
    }

    private func readAloudAction(for message: ChatMessage) -> ReadAloudActionPresentation? {
        guard let selection = readAloudSelection(for: message) else { return nil }
        return readAloudModel.action(for: selection)
    }

    var readAloudSelectionIdentities: [ReadAloudSelectionIdentity] {
        model.renderProjection.visibleEntries.compactMap { entry in
            readAloudSelection(for: entry.message)?.identity
        }
    }

    // MARK: - Scrolling

    func scrollToBottom(using proxy: ScrollViewProxy, animated: Bool) {
        #if DEBUG
        PreviewWay.log("jump to the edge, animated \(animated), \(scrollFollowController.state)")
        #endif
        scrollFollowController.requestFollowBottom()
        if #available(iOS 18.0, *) {
            // Edge jump: the scroll view moves to the content's bottom edge
            // from the lazy list's estimates, never materializing the rows in
            // between. A proxy scroll to the bottom marker would lay out the
            // entire history on a long conversation.
            animatesBottomJump = animated && turnFill.isActive
            scrollBottomJumpToken &+= 1
        } else if animated {
            withAnimation(.easeOut(duration: 0.2)) { scrollToLastRow(using: proxy) }
        } else {
            scrollToLastRow(using: proxy)
        }
    }

    private func scrollToLastRow(using proxy: ScrollViewProxy) {
        if shownActivity != nil {
            proxy.scrollTo(ChatScrollAnchor.activity, anchor: .bottom)
        } else if let last = model.renderProjection.visibleEntries.last {
            proxy.scrollTo(last.message.id, anchor: .bottom)
        }
    }

    /// Once more when the messages around the end are drawn: until then the way
    /// there is a guess.
    func goToBottom(using proxy: ScrollViewProxy, animated: Bool) {
        scrollToBottom(using: proxy, animated: animated)
        settleAtTheEnd(using: proxy, after: .milliseconds(animated ? 400 : 100))
    }

    private func settleAtTheEnd(using proxy: ScrollViewProxy, after wait: Duration) {
        Task {
            try? await Task.sleep(for: wait)
            guard scrollFollowController.shouldFollowContent, !model.messages.isEmpty else { return }
            scrollToBottom(using: proxy, animated: false)
        }
    }
}

/// The messages at the end that are always drawn: about a screen of text, because
/// each one costs time while scrolling. Their first one stays the same while the
/// chat grows, so that nothing above the reader moves.
@MainActor
final class ChatTail {
    private static let least = 2
    private static let screen = 1_000
    private var start: Int?
    private var size = 0

    func start(of count: Int, canMove: Bool, length: (Int) -> Int) -> Int {
        if let start, count - start >= min(Self.least, count), count - start <= size + (canMove ? 6 : 30) { return start }
        var new = count
        var text = 0
        while new > 0, count - new < Self.least || text < Self.screen && count - new < 12 {
            new -= 1
            text += length(new)
        }
        start = new
        size = count - new
        return new
    }
}
