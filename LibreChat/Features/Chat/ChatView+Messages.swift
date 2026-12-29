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
                .id(ObjectIdentifier(chatTail))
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

    private func messageRow(for entry: MessageTree.BranchEntry, showsAuthor: Bool, using proxy: ScrollViewProxy) -> some View {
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
        .modifier(HoldsPage(message: entry.message.id, hold: pageHold, proxy: proxy))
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
        let end = chatTail
        let tail = end.start(of: entries.count, canMove: scrollFollowController.shouldFollowContent) {
            entries[$0].message.plainText.count
        }
        let beginning = end.beginning(of: entries.count) {
            isGoingToFound ? entries.firstIndex { $0.id == messageFocusRequest?.messageID } : nil
        }
        return ScrollView {
            SteadyHeight(known: end.height, rows: entries.count) {
                LazyVStack(spacing: 24) {
                    if model.isShowingCache {
                        Label("Showing saved messages", systemImage: "internaldrive")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    if model.renderProjection.isStructurallyValid {
                        ForEach(entries[..<(end.isWholeChat ? tail : 0)]) { messageRow(for: $0, showsAuthor: showsAuthor, using: proxy) }
                    } else {
                        ContentUnavailableView {
                            Label("Couldn’t show this chat", systemImage: "exclamationmark.triangle")
                        } description: {
                            Text("Some messages are missing or out of order.")
                        } actions: {
                            Button("Try again") { model.loadAgain() }
                                .buttonStyle(.main)
                        }
                        .padding(.top, 60)
                    }

                    // One row, about as tall as the screen. The list only guesses the
                    // height of rows it has not drawn. With small rows at the end, drawing
                    // one changed the guess and the new guess put it away again, for ever.
                    VStack(spacing: 24) {
                        if model.renderProjection.isStructurallyValid {
                            ForEach(entries[tail...]) { messageRow(for: $0, showsAuthor: showsAuthor, using: proxy) }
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
                            // The new list with the older messages would forget an answer.
                            .allowsHitTesting(end.isWholeChat || tail == 0)
                        }
                    }
                    .onGeometryChange(for: ChatTail.Sight?.self) { place in
                        place.bounds(of: .scrollView).flatMap { ChatTail.Sight(of: place.size.height, in: $0) }
                    } action: { sight in
                        end.sight = sight
                        PreviewWay.log("sight \(sight.map { "top \($0.top) below \($0.below)" } ?? "none")")
                        // Right here, so that nobody sees the end first.
                        if let sight, let top = end.keptTop { goToTheTop(top, from: sight, using: proxy) }
                    }
                    .onDisappear { end.sight = nil }
                    .id(ChatScrollAnchor.end)
                }
            }
            .background(alignment: .bottom) {
                Color.clear.frame(height: 1).modifier(ChatBottomOffsetPreferenceEmitter())
            }
            .padding(.horizontal, 16)
            .padding(.top, 18)
            .padding(.bottom, ChatTail.spaceBelow)
            .frame(maxWidth: 860)
            .frame(maxWidth: .infinity)
        }
        .accessibilityIdentifier("chat-view-\(model.conversation.id.rawValue)")
        .defaultScrollAnchor(.bottom)
        .modifier(ChatBeginning(place: beginning))
        .modifier(ChatBottomEdgeJumpGate(token: scrollBottomJumpToken, animates: animatesBottomJump))
        .scrollDismissesKeyboard(.interactively)
        // Tapping the conversation body resigns the composer's focus. The
        // gesture is simultaneous, so buttons, links, text selection, message
        // actions, and scrolling all behave exactly as before, only the
        // keyboard closes. The composer and header live outside this scroll
        // view and are unaffected.
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillChangeFrameNotification)) { _ in
            let state = scrollFollowController.state
            guard !state.isFollowingBottom, !state.isUserInteracting else { return }
            pageHold.keep(for: PageHold.way == "rest" ? nil : .seconds(1))
        }
        .simultaneousGesture(
            TapGesture().onEnded {
                if isComposerFocused {
                    isComposerFocused = false
                }
            }
        )
        .modifier(ChatScrollInteractionModifier(
            began: {
                chatTail.settling?.cancel()
                chatTail.isTouched = true
                chatTail.keptTop = nil
                pageHold.release()
                scrollFollowController.beginUserInteraction()
            },
            ended: {
                scrollFollowController.endUserInteraction()
                if PageHold.way == "rest", !scrollFollowController.shouldFollowContent { pageHold.keep(for: nil) }
                if chatTail.isWaitingForRest { completeChat(using: proxy) }
            }
        ))
        .modifier(ChatScrollGeometryModifier { distanceFromBottom in
            scrollFollowController.updateDistanceFromBottom(distanceFromBottom)
            end.height.setDistanceFromBottom(distanceFromBottom)
        })
        .coordinateSpace(name: ChatScrollAnchor.coordinateSpace)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
            scrollFollowController.updateViewportHeight(height)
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
        pageHold.release()
        scrollFollowController.requestFollowBottom()
        if #available(iOS 18.0, *) {
            // Edge jump: the scroll view moves to the content's bottom edge
            // from the lazy list's estimates, never materializing the rows in
            // between. A proxy scroll to the bottom marker would lay out the
            // entire history on a long conversation.
            animatesBottomJump = animated && turnFill.isActive
            scrollBottomJumpToken &+= 1
        } else if animated {
            withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo(ChatScrollAnchor.end, anchor: .bottom) }
        } else {
            proxy.scrollTo(ChatScrollAnchor.end, anchor: .bottom)
        }
    }

    func goToBottom(using proxy: ScrollViewProxy, animated: Bool) {
        scrollToBottom(using: proxy, animated: animated)
        settleAtTheEnd(using: proxy, after: .milliseconds(animated ? 400 : 100))
    }

    /// A long chat opens with its last messages alone, which are drawn at once.
    /// The older ones come a moment later with a new list: a list that gets them
    /// afterwards, or before the screen knows its margins, can end up empty or at
    /// its first message.
    func showWholeChat(keepingTop top: CGFloat? = nil) {
        guard !chatTail.isWholeChat else { return }
        if chatTail.start ?? 0 > 0 {
            chatTail = ChatTail(isWholeChat: true, keptTop: top, settling: chatTail.settling)
        } else {
            chatTail.isWholeChat = true
        }
    }

    /// A new list would stop the finger that moves this one, so the older messages
    /// wait until it rests. Then the page stays where it was moved to.
    func completeChat(using proxy: ScrollViewProxy) {
        let tail = chatTail
        tail.isWaitingForRest = !tail.isWholeChat && scrollFollowController.state.isUserInteracting
        guard !tail.isWaitingForRest else { return }
        // Close to the end counts as the end for a reply that arrives, but not here.
        let isMoved = tail.isTouched && !tail.isAtItsPlace
        showWholeChat(keepingTop: isMoved ? tail.sight?.top : nil)
        if chatTail.keptTop != nil {
            keepTheTop(using: proxy)
        } else if !isMoved || chatTail !== tail {
            settleAtTheEnd(using: proxy, after: .milliseconds(100))
        }
    }

    @discardableResult
    private func goToTheTop(_ top: CGFloat, from sight: ChatTail.Sight, using proxy: ScrollViewProxy) -> Bool {
        guard abs(sight.top - top) > 1 else { return true }
        proxy.scrollTo(ChatScrollAnchor.end, anchor: sight.anchor(forTop: top))
        return false
    }

    private func keepTheTop(using proxy: ScrollViewProxy) {
        // Passing its end on the way there must not count as going there.
        scrollFollowController.beginUserInteraction()
        chatTail.settling?.cancel()
        chatTail.settling = Task {
            var rests = 0
            var misses = 0
            for _ in 1...40 where rests < 3 {
                if let sight = chatTail.sight {
                    misses = 0
                    rests = goToTheTop(chatTail.keptTop ?? sight.top, from: sight, using: proxy) ? rests + 1 : 0
                } else {
                    rests = 0
                    misses += 1
                    if misses == 8, model.generationSnapshot?.pendingInteraction == nil {
                        misses = 0
                        chatTail = ChatTail(isWholeChat: true, keptTop: chatTail.keptTop, settling: chatTail.settling)
                    }
                }
                try? await Task.sleep(for: .milliseconds(rests == 0 ? 16 : 50))
                guard !Task.isCancelled else { return }
            }
            chatTail.keptTop = nil
            scrollFollowController.endUserInteraction()
        }
    }

    private var staysAtTheEnd: Bool {
        scrollFollowController.shouldFollowContent && !model.messages.isEmpty
    }

    /// Once more when the messages around the end are drawn: until then the way
    /// there is a guess. The list can also correct its length last and then draw
    /// nothing at its end, or draw it too high or too low. Jumping there again
    /// does not wake it, a new one does.
    func settleAtTheEnd(using proxy: ScrollViewProxy, after wait: Duration) {
        chatTail.keptTop = nil
        chatTail.settling?.cancel()
        chatTail.settling = Task {
            try? await Task.sleep(for: wait)
            guard !Task.isCancelled, staysAtTheEnd else { return }
            scrollToBottom(using: proxy, animated: false)
            var misses = 0
            var newLists = 0
            for _ in 1...20 {
                try? await Task.sleep(for: .milliseconds(50))
                guard !Task.isCancelled, staysAtTheEnd else { return }
                misses = chatTail.isAtItsPlace ? 0 : misses + 1
                // What is drawn may still be moving there.
                guard misses >= (chatTail.sight == nil ? 2 : 5) else { continue }
                misses = 0
                // A new list would forget an answer that is only half written.
                if newLists < 2, model.generationSnapshot?.pendingInteraction == nil {
                    newLists += 1
                    chatTail = ChatTail(isWholeChat: true, settling: chatTail.settling)
                } else {
                    proxy.scrollTo(ChatScrollAnchor.end, anchor: .bottom)
                }
            }
        }
    }
}

/// Trial: the page stays at its message while the keyboard comes or goes.
@MainActor
final class PageHold {
    struct Spot: Equatable {
        let message: MessageID
        /// How far the upper edge of the screen is below the top of that message.
        let offset: CGFloat
        let height: CGFloat
        let room: CGFloat
    }

    nonisolated static let way = ProcessInfo.processInfo.environment["PREVIEW_ROOM"] ?? ""
    var now: Spot?
    private(set) var kept: Spot?
    private var tries = 0
    private var ending: Task<Void, Never>?

    func keep(for time: Duration?) {
        guard Self.way != "none", !Self.way.isEmpty else { return }
        kept = kept ?? now
        tries = 0
        PreviewWay.log("keep \(kept.map { "\($0)" } ?? "nothing")")
        ending?.cancel()
        guard let time else { return }
        ending = Task {
            try? await Task.sleep(for: time)
            if !Task.isCancelled { release() }
        }
    }

    func release() {
        if kept != nil { PreviewWay.log("released") }
        ending?.cancel()
        kept = nil
    }

    func moved(to spot: Spot, using proxy: ScrollViewProxy) {
        now = spot
        guard let kept, kept.message != spot.message || abs(kept.offset - spot.offset) > 1, tries < 8 else { return }
        tries += 1
        let spare = kept.height - spot.room
        PreviewWay.log("back \(tries) from \(spot) to \(kept)")
        proxy.scrollTo(kept.message, anchor: UnitPoint(x: 0.5, y: kept.offset / (abs(spare) < 1 ? 1 : spare)))
    }
}

private struct HoldsPage: ViewModifier {
    let message: MessageID
    let hold: PageHold
    let proxy: ScrollViewProxy

    func body(content: Content) -> some View {
        let message = message
        return content.onGeometryChange(for: PageHold.Spot?.self) { place in
            guard let chat = place.bounds(of: .scrollView), (-24 ..< max(place.size.height, 1)).contains(chat.minY) else { return nil }
            return PageHold.Spot(
                message: message, offset: chat.minY.rounded(), height: place.size.height.rounded(), room: chat.height.rounded()
            )
        } action: { spot in
            if let spot { hold.moved(to: spot, using: proxy) }
        }
    }
}

private struct ChatBeginning: ViewModifier {
    let place: UnitPoint

    func body(content: Content) -> some View {
        if #available(iOS 18.0, *) {
            content.defaultScrollAnchor(place, for: .initialOffset)
        } else {
            content
        }
    }
}

/// The messages that make up the end of the chat, about a screen of text. Their
/// first one stays the same while the chat grows, so that nothing moves. A new
/// one makes a new list.
@MainActor
final class ChatTail {
    /// Where they are in the part of the screen between the bars.
    struct Sight: Equatable {
        /// How much of them is above it.
        let top: CGFloat
        /// How far above its lower edge they end.
        let below: CGFloat
        let isTallerThanChat: Bool

        init?(of height: CGFloat, in chat: CGRect) {
            guard chat.minY <= height, chat.maxY >= 0 else { return nil }
            top = chat.minY.rounded()
            below = (chat.maxY - height).rounded()
            isTallerThanChat = height > chat.height
        }

        /// Going there with this anchor leaves `top` of them above the screen.
        func anchor(forTop top: CGFloat) -> UnitPoint {
            let most = self.top - below
            return most > 40 ? UnitPoint(x: 0.5, y: top / most) : .top
        }
    }

    static let spaceBelow: CGFloat = 37
    private static let least = 2
    private static let screen = 1_000
    /// False while a chat opens and shows nothing else.
    var isWholeChat: Bool
    /// Someone put a finger on the list.
    var isTouched = false
    /// The older messages come when the page rests.
    var isWaitingForRest = false
    /// Where the page was moved to while they were alone. Nil once it is there.
    var keptTop: CGFloat?
    /// Nil while the list has not drawn them.
    var sight: Sight?
    var settling: Task<Void, Never>?
    let height = KnownHeight()
    private(set) var start: Int?
    private var size = 0
    private var beginning: UnitPoint?

    init(isWholeChat: Bool = false, keptTop: CGFloat? = nil, settling: Task<Void, Never>? = nil) {
        self.isWholeChat = isWholeChat
        self.keptTop = keptTop
        self.settling = settling
    }

    /// For a chat that rests at its end.
    var isAtItsPlace: Bool {
        guard let sight else { return false }
        let off = sight.below - Self.spaceBelow
        return off > -12 && (off < 12 || !sight.isTallerThanChat)
    }

    /// Where the list is when it comes: at its end, or about where search found a
    /// message. From the end the way there is long, and the list guesses it from the
    /// last messages alone.
    func beginning(of count: Int, found: () -> Int?) -> UnitPoint {
        if let beginning { return beginning }
        guard count > 1 else { return .bottom }
        let new = found().map { UnitPoint(x: 0.5, y: Double($0) / Double(count - 1)) } ?? .bottom
        beginning = new
        return new
    }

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
