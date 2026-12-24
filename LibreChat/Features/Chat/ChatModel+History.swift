import DesignKit
import Foundation
import LibreChatDomain
import LibreChatProtocol
import OSLog

extension ChatModel {
    func loadIfNeeded() async {
        guard state == .idle else { return }
        // Draft hydration runs alongside the message loads instead of ahead
        // of them: the transcript is the thing the user is waiting for.
        func hydrateDraft() async {
            if conversation.isTemporaryConversation {
                draft = ""
            } else {
                draft = await repository.draft(conversationID: conversation.id)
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
        let cacheMs = Date().timeIntervalSince(hydrationStart) * 1000
        let reloadStart = Date()
        await reload()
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
            routingState = previousRoutingState
            historyState = previousHistoryState
            state = previousState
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
                : "Conversation details are unavailable. Sending and attachments remain disabled."
        } catch is CancellationError {
            if !installedAuthoritativeConversation { routingState = previousRoutingState }
            historyState = previousHistoryState
            state = previousState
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
            state = hasBrowsableServerHistory ? .loaded : .failed(error.userFacingMessage)
            isShowingCache = hasBrowsableServerHistory
            if hasBrowsableServerHistory {
                errorMessage = routingError == nil
                    ? "Offline or unavailable. Showing saved messages. Sending is disabled until history refreshes."
                    : "Offline or unavailable. Showing saved messages while conversation details refresh."
            } else if routingError != nil {
                errorMessage = conversation.isTemporaryConversation
                    ? "Temporary Chat details and history are unavailable. This chat is not stored for offline recovery."
                    : "Conversation details and history are unavailable. Your draft is still saved locally."
            } else {
                errorMessage = "Authoritative conversation history is unavailable. Sending remains disabled."
            }
        }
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
        branchSelection[parent] = messageID
    }

    /// Selects the exact ancestor path needed to reveal a message-search hit.
    /// Only the current conversation's authoritative, structurally valid
    /// history is eligible; stale search results never choose a nearby branch.
    func focusSearchResult(
        _ request: ConversationMessageFocusRequest
    ) -> SearchResultFocusOutcome {
        guard !isMutatingMessage, request.conversationID == conversation.id,
              historyState == .authoritative else { return .unavailable }

        let tree = messageTree
        guard tree.isStructurallyValid,
              let focusedSelections = tree.selections(focusing: request.messageID) else {
            errorMessage = "The matched message is no longer available in this conversation."
            return .unavailable
        }

        preferredBranchFocusID = nil
        preferredBranchFallbackID = nil
        branchSelection = tree.validSelections(from: branchSelection)
        branchSelection.merge(focusedSelections) { _, focused in focused }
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
    }
}
