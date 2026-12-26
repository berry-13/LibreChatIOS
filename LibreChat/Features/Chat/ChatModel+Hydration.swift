import DesignKit
import Foundation
import LibreChatDomain
import LibreChatProtocol
import OSLog

extension ChatModel {
    func loadCache() async {
        guard !conversation.isTemporaryConversation else { return }
        do {
            let cached = try await repository.cachedMessages(conversationID: conversation.id)
            guard !cached.isEmpty else { return }
            installMessages(cached)
            isShowingCache = true
            historyState = .cached
            state = .loaded
        } catch {
            AppLog.persistence.error("Message cache read failed.")
        }
    }

    func hydrateConversationRouting(
        conversationID: ConversationID,
        surfaceFailure: Bool
    ) async -> Bool {
        guard !conversationID.isLocalDraft,
              conversation.id == conversationID else { return false }
        routingState = .hydrating
        do {
            let authoritative = try await repository.conversation(id: conversationID)
            try Task.checkCancellation()
            guard conversation.id == conversationID,
                  authoritative.id == conversationID,
                  Self.hasUsableTarget(authoritative) else {
                throw ConversationHydrationFailure.invalidAuthoritativeConversation
            }
            installAuthoritativeConversation(authoritative, expectedID: conversationID)
            return true
        } catch is CancellationError {
            guard conversation.id == conversationID else { return false }
            routingState = .unverified
            return false
        } catch {
            guard conversation.id == conversationID else { return false }
            if error.isUnauthorized {
                await handleUnauthorizedHydrationFailure(error)
                return false
            }
            routingState = .unavailable
            if surfaceFailure {
                errorMessage = "Part of this chat could not be loaded, so you can read but not send."
            }
            return true
        }
    }

    /// Replaces an unsent canvas with a fresh draft in place, model switch,
    /// temporary toggle, preset application, without pushing a new page. The
    /// existing conversation's identity is re-pointed the same way draft
    /// promotion does, so navigation and the sidebar stay on this page.
    func replaceUnsentDraft(with newConversation: LibreChatDomain.Conversation) {
        guard conversation.id != newConversation.id, messages.isEmpty else { return }
        let previousID = conversation.id
        carryUploads(from: conversation, to: newConversation)
        // The typed draft must follow the identity: the manifest moves with
        // the canvas, so text left under the old key becomes unreachable.
        let carriedDraft = draft
        if !carriedDraft.isEmpty {
            let repository = self.repository
            let accountID = self.accountID
            Task {
                await repository.saveDraft(carriedDraft, conversationID: newConversation.id, accountID: accountID)
                await repository.saveDraft("", conversationID: previousID, accountID: accountID)
            }
        }
        draftTask?.cancel()
        comparison = nil
        conversation = newConversation
        // A canvas draft has no server identity to verify: its reviewed target
        // from the target catalog is authoritative from birth, exactly like a
        // freshly mounted draft. Only a server-backed replacement still owes
        // its routing and history hydration. Marking a draft unverified here
        // wedged the model, nothing re-hydrates a local-draft identity.
        if newConversation.id.isLocalDraft {
            routingState = .authoritative
            historyState = .authoritative
        } else {
            routingState = .unverified
            historyState = .notCurrent
        }
        onConversationIdentityChanged(previousID, newConversation)
    }

    /// Files stay in the message box when only the model changes and the new
    /// one takes them. The server keeps files of a temporary chat for a
    /// shorter time, so they cannot cross over in either direction.
    private func carryUploads(
        from old: LibreChatDomain.Conversation,
        to new: LibreChatDomain.Conversation
    ) {
        // One after another, or files could stay behind at a stop between.
        let earlier = lastUploadMove
        guard old.isTemporaryConversation != new.isTemporaryConversation else {
            guard !uploads.isEmpty || preparingAttachmentCount > 0 || uploadMoves > 0 else { return }
            uploadMoves += 1
            lastUploadMove = Task {
                await earlier?.value
                await moveUploads(from: old.id, to: new)
                uploadMoves -= 1
            }
            return
        }
        if preparingAttachmentCount > 0 || uploadMoves > 0 || !uploads.isEmpty { transientNotice = "Attach your files again for this chat." }
        cancelPreparingAttachments()
        removedUploadIDs.formUnion(uploads.map(\.id))
        uploads = []
        lastUploadMove = Task {
            await earlier?.value
            await uploadManager?.discardUploads(for: old.id)
        }
    }

    func moveUploads(from oldID: ConversationID, to new: LibreChatDomain.Conversation) async {
        if await uploadManager?.moveUploads(from: oldID, to: new.id, target: new.target) == false {
            transientNotice = "This model does not take some of your files, so they were removed."
        }
        guard let kept = await uploadManager?.pendingUploads(conversationID: new.id),
              conversation.id == new.id else { return }
        uploads.removeAll { upload in !kept.contains { $0.id == upload.id } }
    }

    @discardableResult
    func promoteLocalConversation(to conversationID: ConversationID) -> Bool {
        guard conversationID != conversation.id else { return true }
        guard conversation.id.isLocalDraft, !conversationID.isLocalDraft else { return false }
        let previousID = conversation.id
        let localConversation = conversation
        // The local draft's routing was client-inferred. Every promotion is
        // immediately followed by an authoritative routing/history fetch, so
        // the inferred target must not leak into the promoted identity.
        conversation = LibreChatDomain.Conversation(
            id: conversationID,
            title: localConversation.title,
            model: localConversation.model,
            updatedAt: Date(),
            target: nil,
            projectID: localConversation.projectID,
            isTemporary: localConversation.isTemporary,
            expiresAt: localConversation.expiresAt
        )
        routingState = .unverified
        historyState = .notCurrent
        // What was typed and picked for the next message while the first one
        // was leaving moves along.
        draftTask?.cancel()
        draftTask = nil
        Task {
            if !draft.isEmpty { await checkpointDraft() }
            await repository.saveDraft("", conversationID: previousID, accountID: accountID)
        }
        Task { await uploadManager?.moveUploads(from: previousID, to: conversationID) }
        onConversationIdentityChanged(previousID, conversation)
        return true
    }

    func installAuthoritativeConversation(
        _ authoritative: LibreChatDomain.Conversation,
        expectedID: ConversationID
    ) {
        guard conversation.id == expectedID,
              authoritative.id == expectedID,
              Self.hasUsableTarget(authoritative) else { return }
        if conversation.target != authoritative.target {
            skillCatalog = nil
            if !selectedSkillNames.isEmpty {
                skillCatalogError = SkillInvocationError.targetChanged.localizedDescription
            }
        }
        let edits = authoritative.target.flatMap { target in
            conversation.target?.hasSameParameterTarget(as: target) == true ? conversation.parameterEdits : nil
        }
        conversation = authoritative
        conversation.parameterEdits = edits
        routingState = .authoritative
        // The server's copy settles a workspace decision whose confirming read
        // failed, as a full reload does on the web. A read still in flight
        // settles itself.
        if let recovery = codeDecisionRecovery, recovery.conversationID == expectedID, recovery.failed {
            codeDecisionRecovery = nil
        }
        // Search/list results may contain only a partial wire projection. A
        // same-ID callback installs the server-owned title, model, project and
        // target into the navigation/list owner without pretending promotion.
        onConversationIdentityChanged(expectedID, authoritative)
    }

    func handleUnauthorizedHydrationFailure(_ error: Error) async {
        routingState = .unavailable
        historyState = .unavailable
        installMessages([])
        isShowingCache = false
        state = .failed(error.userFacingMessage)
        errorMessage = error.userFacingMessage
        await onUnauthorized()
    }

    static func hasUsableTarget(_ conversation: LibreChatDomain.Conversation) -> Bool {
        guard let target = conversation.target else { return false }
        guard GenerationEndpointPolicy.route(for: target).supportsResumableV2 else { return false }
        if target.endpoint == "agents" {
            return target.agentID?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
        }
        return true
    }

    var targetUnavailableReason: String? {
        guard let target = conversation.target else {
            return conversation.id.isLocalDraft
                ? "Choose a model or an agent first."
                : "The model of this chat is not known. Start a new chat and choose one."
        }
        switch GenerationEndpointPolicy.route(for: target) {
        case .resumableV2:
            if target.endpoint == "agents",
               target.agentID?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != false {
                return "The agent of this chat is not known. Start a new chat and choose the agent again."
            }
            return nil
        case .unsupported(.assistantsProtocol):
            return "Chats with assistants can only be read in the app for now. Start a new chat with a model or an agent."
        case .unsupported:
            return "The app cannot send to this chat’s provider. Start a new chat and choose another model."
        }
    }

    static func isLocalMessageID(_ messageID: MessageID) -> Bool {
        messageID.rawValue.hasPrefix("local-user-")
            || messageID.rawValue.hasPrefix("local-assistant-")
    }

    static func isUnsavedMessageID(_ messageID: MessageID) -> Bool {
        let value = messageID.rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty || value == "new" || value.hasPrefix("local-")
    }

    static func containsRawCitationMarker(in text: String) -> Bool {
        if text.lowercased().contains("\\ue20") { return true }
        return text.unicodeScalars.contains { (0xE200...0xE204).contains($0.value) }
    }
}
