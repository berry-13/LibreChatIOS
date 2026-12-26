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
    var chatStateContent: some View {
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
                Haptics.error()
                UIAccessibility.post(notification: .announcement, argument: "Couldn’t load messages. \(message)")
            }
        default:
            // Laid out behind the loading sign: only then is there a place to go to.
            messageList
                .id(ObjectIdentifier(chatEnd))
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

    private var messageList: some View {
        let showsAuthor = showsReplyAuthors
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

                            if entry.siblings.count > 1 {
                                BranchSiblingControl(entry: entry) { messageID in
                                    scrollFollowController.releaseFocus()
                                    model.selectSibling(messageID, under: entry.parent)
                                }
                            }
                        }
                        .background {
                            if found == nil, foundMessageID == entry.message.id {
                                Color.clear.isFoundPlace(foundPlace, share: 0)
                            }
                        }
                        .modifier(ChatTurnRow(role: turnRole(of: entry), fill: turnFill))
                        .id(entry.message.id)
                    }
                }

                if let snapshot = model.generationSnapshot {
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
                }

                if !model.messages.isEmpty {
                    Color.clear
                        .frame(height: 1)
                        .id(ChatScrollAnchor.bottom)
                        .modifier(ChatBottomOffsetPreferenceEmitter())
                        .isChatEnd(chatEnd)
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 18)
            .padding(.bottom, 12)
            .frame(maxWidth: 860)
            .frame(maxWidth: .infinity)
        }
        .accessibilityIdentifier("chat-view-\(model.conversation.id.rawValue)")
        .modifier(EndAnchorTrial(followsEnd: FindTrial.kind != "c" || foundMessageID == nil))
        .modifier(ChatBottomEdgeJumpGate(token: scrollBottomJumpToken, animates: animatesBottomJump))
        .modifier(FindOffsetTrial(token: findToken, y: findOffset))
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
                chatEnd.search?.cancel()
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
        scrollFollowController.requestFollowBottom()
        if #available(iOS 18.0, *) {
            // Edge jump: the scroll view moves to the content's bottom edge
            // from the lazy list's estimates, never materializing the rows in
            // between. A proxy scroll to the bottom marker would lay out the
            // entire history on a long conversation.
            animatesBottomJump = animated && turnFill.isActive
            scrollBottomJumpToken &+= 1
        } else if animated {
            withAnimation(.easeOut(duration: 0.2)) {
                proxy.scrollTo(ChatScrollAnchor.bottom, anchor: .bottom)
            }
        } else {
            proxy.scrollTo(ChatScrollAnchor.bottom, anchor: .bottom)
        }
    }

    /// Also from far away. The list only guesses the length of messages it has
    /// not drawn, so a long jump can end far below the last one, where there is
    /// nothing. A new list starts at the real end, as when a chat opens.
    func goToBottom(using proxy: ScrollViewProxy, animated: Bool) {
        scrollToBottom(using: proxy, animated: animated)
        chatEnd.search?.cancel()
        chatEnd.search = Task {
            try? await Task.sleep(for: .milliseconds(animated ? 400 : 100))
            // It can take a moment until the end is drawn.
            for _ in 1...3 {
                if Task.isCancelled || chatEnd.isInSight || model.messages.isEmpty { return }
                try? await Task.sleep(for: .milliseconds(60))
            }
            guard !Task.isCancelled, !chatEnd.isInSight else { return }
            // A new list would forget an answer that is only half written.
            guard model.generationSnapshot?.pendingInteraction == nil else {
                return proxy.scrollTo(ChatScrollAnchor.bottom, anchor: .bottom)
            }
            chatEnd = ChatEnd()
            scrollFollowController.requestFollowBottom()
        }
    }
}

/// The end of the chat, and the way there. A new one makes a new list.
@MainActor
final class ChatEnd {
    /// False while it is not drawn.
    var isInSight = false
    var search: Task<Void, Never>?
}

private extension View {
    func isChatEnd(_ end: ChatEnd) -> some View {
        onGeometryChange(for: Bool.self) { place in
            guard let chat = place.bounds(of: .scrollView) else { return false }
            return chat.minY <= place.size.height && chat.maxY >= 0
        } action: { end.isInSight = $0 }
            .onDisappear { end.isInSight = false }
    }
}

@MainActor
enum FindTrial {
    static let kind = ProcessInfo.processInfo.environment["PREVIEW_FIND"] ?? "a"
    static var geometry = "-"
    static var y: CGFloat = 0
    static var height: CGFloat = 0
    static func log(_ line: String) {
        guard let file = fopen("/tmp/preview-find.txt", "a") else { return }
        fputs("\(kind) \(Date().timeIntervalSince1970) \(line)\n", file)
        fclose(file)
    }
}

private struct EndAnchorTrial: ViewModifier {
    let followsEnd: Bool
    func body(content: Content) -> some View {
        if #available(iOS 18.0, *) {
            content.defaultScrollAnchor(.bottom).defaultScrollAnchor(followsEnd ? .bottom : nil, for: .sizeChanges)
        } else {
            content.defaultScrollAnchor(.bottom)
        }
    }
}

private struct FindOffsetTrial: ViewModifier {
    let token: Int
    let y: CGFloat
    func body(content: Content) -> some View {
        if #available(iOS 18.0, *) {
            content.modifier(Mover(token: token, y: y))
        } else {
            content
        }
    }

    @available(iOS 18.0, *)
    private struct Mover: ViewModifier {
        let token: Int
        let y: CGFloat
        func body(content: Content) -> some View {
            content
                .background { ScrollFinder(token: token, y: y) }
                .onScrollGeometryChange(for: ScrollGeometry.self) { $0 } action: { _, now in
                    FindTrial.y = now.contentOffset.y
                    FindTrial.height = now.containerSize.height
                    FindTrial.geometry = "y \(Int(now.contentOffset.y)) of \(Int(now.contentSize.height)) box \(Int(now.containerSize.height))"
                }
        }
    }
}

/// Moves the scroll view under the list by a plain distance.
private struct ScrollFinder: UIViewRepresentable {
    let token: Int
    let y: CGFloat

    final class Coordinator { var token = 0 }
    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.isUserInteractionEnabled = false
        return view
    }

    func updateUIView(_ view: UIView, context: Context) {
        guard token != context.coordinator.token else { return }
        context.coordinator.token = token
        func scrolls(in root: UIView) -> UIScrollView? {
            if let scroll = root as? UIScrollView, scroll.bounds.height > 200 { return scroll }
            for child in root.subviews { if let found = scrolls(in: child) { return found } }
            return nil
        }
        var root: UIView? = view.superview
        while let current = root {
            if let scroll = scrolls(in: current) {
                FindTrial.log("move \(Int(scroll.contentOffset.y)) to \(Int(y))")
                scroll.setContentOffset(CGPoint(x: 0, y: y), animated: false)
                return
            }
            root = current.superview
        }
        FindTrial.log("no scroll view")
    }
}
