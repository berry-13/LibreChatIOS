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

    /// Belongs to the last row, whichever that is.
    private func endMark(of row: some Hashable, using proxy: ScrollViewProxy) -> some View {
        Color.clear
            .frame(height: 1)
            .modifier(ChatBottomOffsetPreferenceEmitter())
            .isChatEnd(chatEnd, of: row) {
                // Put away by the list itself, when a chat opens or fresh messages
                // change its guess.
                #if DEBUG
                PreviewWay.log("put away, searching \(chatEnd.isSearching), \(scrollFollowController.state)")
                #endif
                guard scrollFollowController.shouldFollowContent, !chatEnd.isSearching else { return }
                findTheEnd(using: proxy, after: .milliseconds(150))
            }
    }

    private func messageList(using proxy: ScrollViewProxy) -> some View {
        let showsAuthor = showsReplyAuthors
        let activity = shownActivity
        return ScrollView {
            LazyVStack(spacing: 24) {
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
                    ForEach(model.renderProjection.visibleEntries) { entry in
                        ZStack(alignment: .top) {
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

                            // Part of the row, not behind it: the list only finds
                            // the way to what it lays out itself.
                            if let readFrom, foundMessageID == entry.message.id {
                                Color.clear
                                    .frame(height: 1)
                                    .isFoundPlace(foundPlace, share: 0, isLine: true)
                                    .id(ChatScrollAnchor.found)
                                    .padding(.top, readFrom)
                                    .accessibilityHidden(true)
                            }
                        }
                        .background {
                            if found == nil, readFrom == nil, foundMessageID == entry.message.id {
                                Color.clear.isFoundPlace(foundPlace, share: 0)
                            }
                        }
                        .remembersReading(of: entry.message.id, in: readingSpot)
                        .modifier(ChatTurnRow(role: turnRole(of: entry), fill: turnFill))
                        .background(alignment: .bottom) {
                            if activity == nil, entry.id == model.renderProjection.visibleEntries.last?.id {
                                endMark(of: entry.message.id, using: proxy)
                            }
                        }
                        .id(entry.message.id)
                    }
                }

                // Never an empty row or one that is only a mark: the list guesses
                // the height of what it has not drawn from the average message, and
                // measured such a row for ever when it left the screen.
                if let snapshot = activity {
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
                    .background(alignment: .bottom) { endMark(of: ChatScrollAnchor.activity, using: proxy) }
                    .id(ChatScrollAnchor.activity)
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 18)
            .padding(.bottom, 37)
            .frame(maxWidth: 860)
            .frame(maxWidth: .infinity)
        }
        .onAppear { chatEnd.isListShown = true }
        .onDisappear { chatEnd.isListShown = false }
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
            began: {
                chatEnd.stopSearch()
                scrollFollowController.beginUserInteraction()
            },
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
            turnFill.viewportHeight = height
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

    private func scrollToLastRow(using proxy: ScrollViewProxy, anchor: UnitPoint = .bottom) {
        if shownActivity != nil {
            proxy.scrollTo(ChatScrollAnchor.activity, anchor: anchor)
        } else if let last = model.renderProjection.visibleEntries.last {
            proxy.scrollTo(last.message.id, anchor: anchor)
        }
    }

    /// The list only guesses the length of messages it has not drawn, so a jump
    /// can end far below the last one, where there is nothing.
    func goToBottom(using proxy: ScrollViewProxy, animated: Bool) {
        // Seen before the jump is not seen after it: a row the list has put aside
        // no longer says where it is.
        if !scrollFollowController.state.isFollowingBottom { chatEnd.rowInSight = nil }
        scrollToBottom(using: proxy, animated: animated)
        findTheEnd(using: proxy, after: .milliseconds(animated ? 400 : 100))
    }

    /// With nothing drawn, the list does not correct itself. As on the way to a
    /// found message, it is asked for the last one until that is there.
    private func findTheEnd(using proxy: ScrollViewProxy, after wait: Duration) {
        chatEnd.startSearch {
            try? await Task.sleep(for: wait)
            var lostFor = 0
            var restsFor = 0
            for _ in 1 ... 60 where restsFor < 3 {
                guard !Task.isCancelled, chatEnd.isListShown, !model.messages.isEmpty else { return }
                if chatEnd.isInSight {
                    restsFor += 1
                    // The last message is not all there is: some room below it, too.
                    if lostFor > 0 { scrollToBottom(using: proxy, animated: false) }
                    lostFor = 0
                } else {
                    restsFor = 0
                    lostFor += 1
                    #if DEBUG
                    PreviewWay.log("lost \(lostFor), \(scrollFollowController.state)")
                    #endif
                    // First to its top: going further down in a message the list has
                    // not measured can freeze the app.
                    withAnimation(lostFor.isMultiple(of: 3) ? .linear(duration: 0.1) : nil) {
                        scrollToLastRow(using: proxy, anchor: lostFor % 6 < 2 ? .top : .bottom)
                    }
                }
                try? await Task.sleep(for: .milliseconds(50))
            }
        }
    }
}

/// The end of the chat, and the way there.
@MainActor
final class ChatEnd {
    /// The last row, while its end is on the screen.
    var rowInSight: AnyHashable?
    var isInSight: Bool { rowInSight != nil }
    /// False while another screen covers the chat.
    var isListShown = false
    private var search: Task<Void, Never>?
    var isSearching: Bool { search != nil }

    func startSearch(_ look: @escaping @MainActor () async -> Void) {
        search?.cancel()
        search = Task {
            await look()
            if !Task.isCancelled { search = nil }
        }
    }

    func stopSearch() {
        search?.cancel()
        search = nil
    }
}

private extension View {
    /// Once another row is the last one, this one no longer counts.
    func isChatEnd(_ end: ChatEnd, of row: some Hashable, putAway: @escaping () -> Void) -> some View {
        let row = AnyHashable(row)
        func leave() { if end.rowInSight == AnyHashable(row) { end.rowInSight = nil } }
        // The position and not only yes or no, so that it answers again after
        // every move.
        return onGeometryChange(for: CGFloat?.self) { place in
            guard let chat = place.bounds(of: .scrollView),
                  chat.minY <= place.size.height, chat.maxY >= 0 else { return nil }
            return chat.maxY.rounded()
        } action: { PreviewWay.log("end \(row) \(String(describing: $0))"); if $0 != nil { end.rowInSight = AnyHashable(row) } else { leave() } }
            .onDisappear {
                guard end.rowInSight == nil || end.rowInSight == AnyHashable(row) else { return }
                end.rowInSight = nil
                putAway()
            }
    }
}
