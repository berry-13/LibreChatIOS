import DesignKit
import Foundation
import LibreChatDomain
import LibreChatProtocol
import OSLog

extension ChatModel {
    /// `onMessages` runs once the saved messages are there and again after the
    /// server's, before the rest of the loading.
    func loadIfNeeded(onMessages: @MainActor () -> Void = {}) async {
        guard state == .idle else { return }
        // Draft hydration runs alongside the message loads instead of ahead
        // of them: the transcript is the thing the user is waiting for.
        func hydrateDraft() async {
            if conversation.isTemporaryConversation {
                draft = ""
            } else {
                let id = conversation.id
                draft = await repository.draft(conversationID: id)
                draftAsSaved = id
            }
            isDraftLoaded = true
            #if DEBUG
            // UI-test seeding: fill the draft from the launch environment so
            // E2E runs never depend on synthesized keyboard focus.
            if draft.isEmpty, let seededDraft = ProcessInfo.processInfo.environment["E2E_DRAFT"] {
                draft = seededDraft
                draftChanged()
            }
            #endif
            observeUploads()
        }

        if conversation.id.isLocalDraft {
            await hydrateDraft()
            state = .loaded
            return
        }
        async let draftHydration: Void = hydrateDraft()
        let hydrationStart = Date()
        await loadCache()
        if historyState == .cached { onMessages() }
        let cacheMs = Date().timeIntervalSince(hydrationStart) * 1000
        let reloadStart = Date()
        await reload()
        onMessages()
        let reloadMs = Date().timeIntervalSince(reloadStart) * 1000
        await draftHydration
        await recoverGenerationIfNeeded()
        await refreshFollowUpState()
        if messages.count >= 500 || cacheMs > 250 || reloadMs > 250 {
            AppLog.perf.debug(
                "chat-hydration conversation=\(self.conversation.id.rawValue, privacy: .private) cacheMs=\(Int(cacheMs)) reloadMs=\(Int(reloadMs)) messages=\(self.messages.count)"
            )
        }
    }

    /// The chat is only partly there and nothing is working on it, so nothing
    /// can be sent until it is loaded again.
    var needsReload: Bool {
        guard !conversation.id.isLocalDraft,
              !isStreaming,
              activeGeneration == nil,
              !isMutatingMessage,
              messageFeedbackOperation == nil,
              promptResubmitOperation == nil,
              responseRegenerationOperation == nil else { return false }
        return routingState == .unavailable
            || historyState == .cachedAfterFailure
            || historyState == .unavailable
            || (state == .loaded && historyState == .notCurrent)
    }

    var isReloading: Bool { routingState == .hydrating || historyState == .loading }

    /// For the buttons: a second tap waits for the first, and leaving the chat
    /// ends it, so a late answer cannot bring back a chat put away meanwhile.
    func loadAgain() {
        guard !isReloading, loadAgainTask == nil else { return }
        loadAgainTask = Task {
            await reload()
            loadAgainTask = nil
        }
    }

    func reload() async {
        guard !isMutatingMessage,
              messageFeedbackOperation == nil,
              promptResubmitOperation == nil,
              responseRegenerationOperation == nil else { return }
        if conversation.id.isLocalDraft {
            state = .loaded
            return
        }
        let expectedConversationID = conversation.id
        let previousState = state
        let previousRoutingState = routingState
        let previousHistoryState = historyState
        if messages.isEmpty { state = .loading }
        routingState = .hydrating
        historyState = .loading

        var routingError: Error?
        var installedAuthoritativeConversation = false
        do {
            let authoritative = try await repository.conversation(id: expectedConversationID)
            try Task.checkCancellation()
            guard conversation.id == expectedConversationID,
                  authoritative.id == expectedConversationID,
                  Self.hasUsableTarget(authoritative) else {
                throw ConversationHydrationFailure.invalidAuthoritativeConversation
            }
            installAuthoritativeConversation(authoritative, expectedID: expectedConversationID)
            installedAuthoritativeConversation = true
        } catch is CancellationError {
            leaveReload(to: previousState, previousRoutingState, previousHistoryState)
            return
        } catch {
            if error.isUnauthorized {
                await handleUnauthorizedHydrationFailure(error)
                return
            }
            routingState = .unavailable
            routingError = error
        }

        do {
            let fetchStart = Date()
            let authoritativeMessages = try await repository.messages(
                conversationID: expectedConversationID
            )
            let fetchMs = Date().timeIntervalSince(fetchStart) * 1000
            try Task.checkCancellation()
            guard conversation.id == expectedConversationID else { return }
            let installStart = Date()
            installMessages(authoritativeMessages)
            let installMs = Date().timeIntervalSince(installStart) * 1000
            if authoritativeMessages.count >= 500 || fetchMs > 250 || installMs > 250 {
                AppLog.perf.debug(
                    "chat-reload fetchMs=\(Int(fetchMs)) installMs=\(Int(installMs)) count=\(authoritativeMessages.count)"
                )
            }
            uncertainFeedbackTargets.removeAll()
            historyState = .authoritative
            state = .loaded
            isShowingCache = false
            errorMessage = routingError == nil
                ? nil
                : "Part of this chat could not be loaded, so you can read but not send."
        } catch is CancellationError {
            leaveReload(
                to: previousState, installedAuthoritativeConversation ? routingState : previousRoutingState,
                previousHistoryState
            )
            return
        } catch {
            if error.isUnauthorized {
                await handleUnauthorizedHydrationFailure(error)
                return
            }
            let hasBrowsableServerHistory = messages.contains {
                !$0.id.rawValue.hasPrefix("local-")
            }
            historyState = hasBrowsableServerHistory ? .cachedAfterFailure : .unavailable
            // With nothing to show, the page itself says what happened.
            state = hasBrowsableServerHistory ? .loaded : .failed(
                conversation.isTemporaryConversation
                    ? "Temporary chats are not saved on this device. \(error.userFacingMessage)"
                    : error.userFacingMessage
            )
            isShowingCache = hasBrowsableServerHistory
            errorMessage = if hasBrowsableServerHistory {
                "The newest messages could not be loaded. You see the saved ones and cannot send yet."
            } else if messages.isEmpty {
                nil
            } else {
                "This chat could not be loaded, so the reply is not shown yet."
            }
        }
    }

    /// Two loads can overlap. The one that is cut off must not undo what the
    /// other one brought, nor go back to a state that waits for a load.
    private func leaveReload(to state: State, _ routing: RoutingState, _ history: HistoryState) {
        if self.state == .loading { self.state = state == .loading ? .idle : state }
        if routingState == .hydrating { routingState = routing == .hydrating ? .unverified : routing }
        if historyState == .loading {
            historyState = history == .loading ? (isShowingCache ? .cached : .notCurrent) : history
        }
    }

    /// What another device wrote into this chat while the app was away, or the
    /// next message would go below an old one. Says nothing when it cannot be
    /// had: what is shown stays.
    func showMessagesFromElsewhere() async {
        guard canTakeNewMessages else { return }
        let id = conversation.id
        let shown = messages
        guard let newer = try? await repository.messages(conversationID: id) else { return }
        // Something may have been written here while they were on their way.
        guard conversation.id == id, canTakeNewMessages, messages == shown,
              !newer.isEmpty, newer != shown else { return }
        installMessages(newer)
    }

    private var canTakeNewMessages: Bool {
        !conversation.id.isLocalDraft && state == .loaded && historyState == .authoritative
            && !isStreaming && activeGeneration == nil && !isMutatingMessage
            && messageFeedbackOperation == nil && artifactEditOperation == nil
            && promptResubmitOperation == nil && responseRegenerationOperation == nil
            && !messages.contains { $0.id.rawValue.hasPrefix("local-") }
    }

    func selectSibling(
        _ messageID: MessageID,
        under parent: MessageTree.BranchParent
    ) {
        guard !isMutatingMessage,
              promptResubmitOperation == nil,
              responseRegenerationOperation == nil else { return }
        let tree = messageTree
        guard tree.isStructurallyValid,
              let siblingSelection = tree.siblings(containing: messageID) else { return }
        let resolvedParent: MessageTree.BranchParent = siblingSelection.parentMessageID
            .map(MessageTree.BranchParent.message) ?? .root
        guard resolvedParent == parent else { return }
        keptMessageID = messageID
        branchSelection[parent] = messageID
    }

    /// Selects the exact ancestor path needed to reveal a message-search hit.
    /// Only the current conversation's structurally valid history is eligible;
    /// stale search results never choose a nearby branch. Saved messages will
    /// do, but only the server's can say that a message is gone.
    func focusSearchResult(
        _ request: ConversationMessageFocusRequest
    ) -> SearchResultFocusOutcome {
        guard !isMutatingMessage, request.conversationID == conversation.id else { return .unavailable }

        let tree = messageTree
        guard tree.isStructurallyValid,
              let focusedSelections = tree.selections(focusing: request.messageID) else {
            guard historyState == .authoritative else { return .notLoaded }
            if request.offset == nil { errorMessage = "The message you looked for is no longer in this chat." }
            return .unavailable
        }

        preferredBranchFocusID = nil
        preferredBranchFallbackID = nil
        branchSelection = tree.validSelections(from: branchSelection)
        branchSelection.merge(focusedSelections) { _, focused in focused }
        keptMessageID = request.messageID
        return .focused(request.messageID)
    }

    func rebuildChatRenderProjection() {
        let rebuildStart = Date()
        let tree = MessageTree(messages: messages)
        cachedMessageTree = tree
        let treeMs = Date().timeIntervalSince(rebuildStart) * 1000
        let entries = tree.projection(selectedChildByParent: branchSelection)?.entries ?? []
        let projectionMs = Date().timeIntervalSince(rebuildStart) * 1000 - treeMs
        let visibleMessages = entries.map(\.message)
        let lastMessage = visibleMessages.last
        let lastMessageID = lastMessage?.id
        let lastPlainText = lastMessage?.plainText
        let prior = renderProjection
        let plainTextChanged = prior.lastVisibleMessageID != lastMessageID
            || prior.lastVisiblePlainText != lastPlainText

        renderProjection = ChatRenderProjection(
            revision: prior.revision &+ 1,
            isStructurallyValid: tree.isStructurallyValid,
            visibleEntries: entries,
            visibleMessages: visibleMessages,
            visibleMessageCount: visibleMessages.count,
            lastVisibleMessageID: lastMessageID,
            lastVisiblePlainTextRevision: plainTextChanged
                ? prior.lastVisiblePlainTextRevision &+ 1
                : prior.lastVisiblePlainTextRevision,
            lastVisiblePlainText: lastPlainText
        )
        if messages.count >= 500 {
            AppLog.perf.debug(
                "chat-rebuild treeMs=\(Int(treeMs)) projectionMs=\(Int(projectionMs)) finalizeMs=\(Int(Date().timeIntervalSince(rebuildStart) * 1000 - treeMs - projectionMs)) count=\(self.messages.count)"
            )
        }
    }

    func installMessages(_ authoritativeMessages: [ChatMessage]) {
        let installStart = Date()
        messages = authoritativeMessages
        let assignMs = Date().timeIntervalSince(installStart) * 1000
        reconcileBranchSelection()
        if authoritativeMessages.count >= 500 {
            AppLog.perf.debug(
                "chat-install assignMs=\(Int(assignMs)) reconcileMs=\(Int(Date().timeIntervalSince(installStart) * 1000 - assignMs)) count=\(authoritativeMessages.count)"
            )
        }
    }

    /// Retain only exact direct-child selections in the current graph, then
    /// restore a generation-proven branch when its response (or, during a
    /// partial save, its parent) exists. No timestamp/text heuristic is used.
    func reconcileBranchSelection() {
        let tree = messageTree
        guard tree.isStructurallyValid else {
            branchSelection = [:]
            return
        }

        // Nothing chosen since this chat opened: return to where it was left.
        let remembered = branchSelection.isEmpty
            ? branchMemory?.leaf(for: branchMemoryKey).flatMap(tree.selections(focusing:))
            : nil
        branchSelection = tree.validSelections(from: branchSelection)
        if let remembered {
            branchSelection.merge(remembered) { _, kept in kept }
        }
        let focusSelections = preferredBranchFocusID
            .flatMap(tree.selections(focusing:))
            ?? preferredBranchFallbackID.flatMap(tree.selections(focusing:))
        if let focusSelections {
            branchSelection.merge(focusSelections) { _, focused in focused }
        }
        if let kept = keptMessageID.flatMap(tree.selections(focusing:)) {
            branchSelection.merge(kept) { _, kept in kept }
        }
    }
}
