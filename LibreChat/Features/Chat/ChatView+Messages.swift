import DesignKit
import LibreChatDomain
import SwiftUI

extension ChatView {
    @ViewBuilder
    var chatStateContent: some View {
        switch model.state {
        case .idle, .loading:
            ProgressView("Loading messages…")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        case let .failed(message) where model.messages.isEmpty:
            ContentUnavailableView {
                Label("Couldn’t load messages", systemImage: "exclamationmark.bubble")
            } description: {
                Text(message)
            } actions: {
                Button("Try again") { Task { await model.reload() } }
                    .buttonStyle(.borderedProminent)
            }
        default:
            messageList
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

    private var messageList: some View {
        ScrollView {
            LazyVStack(spacing: 24) {
                if model.isShowingCache {
                    Label("Showing saved messages", systemImage: "internaldrive")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                if model.messages.isEmpty {
                    // The blank canvas brands itself with the selected
                    // provider's or agent's own icon and greets with the
                    // classic LibreChat-web schedule phrases, the model
                    // name stays in the pill where it belongs. A temporary
                    // canvas names its mode instead, so the privacy state is
                    // legible without the removed banner.
                    VStack(spacing: 18) {
                        if model.conversation.isTemporaryConversation {
                            Image(systemName: "clock.arrow.circlepath")
                                .font(.system(size: 44, weight: .medium))
                                .foregroundStyle(.primary)
                                .accessibilityHidden(true)
                            Text("Temporary chat")
                                .font(.system(size: 26, weight: .medium))
                                .foregroundStyle(.primary)
                            Text("This chat won't appear in your history and will be deleted automatically.")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.center)
                                .padding(.horizontal, 24)
                        } else if let option = currentCanvasOption {
                            canvasBrandIcon(for: option)
                            Text(LibreChatGreeting.resolved(userName: promptUserName))
                                .font(.system(size: 26, weight: .medium))
                                .foregroundStyle(.primary)
                                .multilineTextAlignment(.center)
                                .padding(.horizontal, 24)
                        } else {
                            BrandIconSkeleton()
                            Text(LibreChatGreeting.resolved(userName: promptUserName))
                                .font(.system(size: 26, weight: .medium))
                                .foregroundStyle(.primary)
                                .multilineTextAlignment(.center)
                                .padding(.horizontal, 24)
                        }
                    }
                    .frame(maxWidth: .infinity)
                    // The branding floats in the middle of the visible
                    // canvas, like ChatGPT, instead of hugging the top.
                    .containerRelativeFrame(.vertical)
                    .accessibilityElement(children: .combine)
                } else if !model.renderProjection.isStructurallyValid {
                    ContentUnavailableView(
                        "Conversation branches unavailable",
                        systemImage: "exclamationmark.triangle",
                        description: Text(
                            "LibreChat returned an inconsistent message tree. Refresh before continuing this conversation."
                        )
                    )
                    .padding(.top, 60)
                } else {
                    ForEach(model.renderProjection.visibleEntries) { entry in
                        VStack(spacing: 6) {
                            MessageRow(
                                message: entry.message,
                                isStreaming: model.isStreaming
                                    && entry.message.id.rawValue.hasPrefix("local-assistant-"),
                                onCitationSelected: { citationSelection = $0 },
                                onArtifactSelected: { artifactSelection = $0 },
                                onGeneratedFileSelected: { generatedFileSelection = $0 },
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

                            if entry.siblings.count > 1 {
                                BranchSiblingControl(entry: entry) { messageID in
                                    model.selectSibling(messageID, under: entry.parent)
                                }
                            }
                        }
                        .id(entry.message.id)
                    }
                }

                if let snapshot = model.generationSnapshot {
                    GenerationActivityView(
                        snapshot: snapshot,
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

                // The invisible scroll anchor only matters once there is a
                // thread to scroll: on a blank canvas it would add rows and
                // spacing on top of the full-height branding, making the
                // view scrollable despite fitting the viewport.
                if !model.messages.isEmpty {
                    Color.clear
                        .frame(height: 1)
                        .id(ChatScrollAnchor.bottom)
                        .modifier(ChatBottomOffsetPreferenceEmitter())
                }
            }
            .padding(.horizontal, 16)
            // A blank canvas must exactly fill the viewport, no vertical
            // padding, so the centered branding leaves nothing to scroll.
            .padding(.top, model.messages.isEmpty ? 0 : 18)
            .padding(.bottom, model.messages.isEmpty ? 0 : 12)
            .frame(maxWidth: 860)
            .frame(maxWidth: .infinity)
        }
        .accessibilityIdentifier("chat-view-\(model.conversation.id.rawValue)")
        .defaultScrollAnchor(.bottom)
        .modifier(ChatBottomEdgeJumpGate(token: scrollBottomJumpToken))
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
        // The empty canvas fits its viewport exactly, so it never rubber-bands.
        .scrollBounceBehavior(model.messages.isEmpty ? .basedOnSize : .automatic)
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
            if chatViewportHeight != height {
                chatViewportHeight = height
            }
            scrollFollowController.updateViewportHeight(height)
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
            scrollBottomJumpToken &+= 1
        } else if animated {
            withAnimation(.easeOut(duration: 0.2)) {
                proxy.scrollTo(ChatScrollAnchor.bottom, anchor: .bottom)
            }
        } else {
            proxy.scrollTo(ChatScrollAnchor.bottom, anchor: .bottom)
        }
    }
}
