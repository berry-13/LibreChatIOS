import DesignKit
import Foundation
import LibreChatDomain
import LibreChatProtocol

extension ChatModel {
    var canSend: Bool {
        canStartTurn
            && skillSelectionDisabledReason == nil
            && uploadStatusMessage == nil
            && isCodeWorkspaceReady
            && !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// Whether a new turn can start at all, apart from the composer's own
    /// draft, uploads and skill picks. An App message needs only this.
    var canStartTurn: Bool {
        state == .loaded
            && isDraftLoaded
            && !isStreaming
            && followUpOperation == nil
            && activeGeneration == nil
            && messageEditOperation == nil
            && messageFeedbackOperation == nil
            && artifactEditOperation == nil
            && promptResubmitOperation == nil
            && responseRegenerationOperation == nil
            && conversationForkOperation == nil
            && canGenerateRemotely()
            && routingState == .authoritative
            && historyState == .authoritative
            && hasValidMessageTree
            && hasSendableBranchParent
            && Self.hasUsableTarget(conversation)
    }

    /// Drafting is local-first: a compatibility or connectivity restriction
    /// prevents remote submission, not writing and saving the next request.
    var canEditDraft: Bool {
        isDraftLoaded
            && promptResubmitOperation == nil
            && responseRegenerationOperation == nil
            && conversationForkOperation == nil
    }

    var canExportSelectedBranch: Bool {
        !isStreaming && visibleMessages.contains {
            !$0.plainText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }

    var selectedBranchTranscript: String {
        ConversationTranscript.markdown(
            title: conversation.title,
            messages: visibleMessages
        )
    }

    /// Prompt insertion is deliberately a local draft mutation. It never
    /// invokes generation and never replaces text the user already authored.
    @discardableResult
    func insertPromptIntoDraft(_ text: String) -> Bool {
        guard canEditDraft,
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        if draft.isEmpty {
            draft = text
        } else {
            let separator = draft.hasSuffix("\n") ? "\n" : "\n\n"
            draft += separator + text
        }
        draftChanged()
        return true
    }

    /// Dictation is always a draft edit, never a send action. Existing text is
    /// preserved so the user can review the combined prompt before admission.
    @discardableResult
    func insertTranscriptionIntoDraft(_ text: String) -> Bool {
        guard canEditDraft else { return false }
        guard let merged = VoiceDictationDraft.merging(existing: draft, transcript: text) else {
            return false
        }
        draft = merged
        draftChanged()
        return true
    }

    var generationDisabledReason: String? {
        guard canGenerateRemotely() else {
            return compatibilityWarning() ?? "Sending is unavailable while offline."
        }
        // Transitional hydration states stay silent: the composer already
        // gates sending through `canSend`, and a frame of "verifying" copy
        // above the composer is noise, not information.
        guard routingState == .authoritative else { return nil }
        if let reason = targetUnavailableReason {
            return reason
        }
        guard historyState == .authoritative else { return nil }
        guard hasValidMessageTree else {
            return "LibreChat returned an inconsistent message tree. Refresh before sending."
        }
        guard hasSendableBranchParent else {
            return "Select a complete saved conversation branch before sending."
        }
        if let skillSelectionDisabledReason { return skillSelectionDisabledReason }
        return nil
    }

    var canStageAttachments: Bool {
        isDraftLoaded
            && (isStreaming || activeGeneration == nil)
            && promptResubmitOperation == nil
            && responseRegenerationOperation == nil
            && conversationForkOperation == nil
            && uploadManager != nil
            && hasValidMessageTree
            && routingState == .authoritative
            && Self.hasUsableTarget(conversation)
    }

    /// Target changes in the pinned LibreChat frontend normally begin a new
    /// conversation. Until native modular multi-chat exists, allow that
    /// transition only when leaving this screen cannot orphan an in-flight
    /// operation or silently retarget staged files.
    var canStartNewChatWithAnotherTarget: Bool {
        targetSwitchDisabledReason == nil
    }

    var targetSwitchDisabledReason: String? {
        if conversation.id.isLocalDraft, messages.isEmpty, !isStreaming {
            // An unsent canvas is exactly where the top-bar model dropdown
            // lives: switching re-points the draft in place, so it stays
            // allowed without waiting for routing verification.
            return nil
        }
        guard canGenerateRemotely() else {
            return compatibilityWarning() ?? "New chats are unavailable while offline."
        }
        guard !isStreaming, activeGeneration == nil, !isStopping else {
            return "Finish, stop, or resume the current response before starting another chat."
        }
        guard uploads.isEmpty else {
            return "Remove or send this chat’s attachments before choosing another target."
        }
        guard messageEditOperation == nil,
              messageFeedbackOperation == nil,
              promptResubmitOperation == nil,
              responseRegenerationOperation == nil,
              conversationForkOperation == nil,
              steeringOperation == nil,
              followUpOperation == nil,
              !isRespondingToInteraction else {
            return "Finish the current chat action before starting another chat."
        }
        return nil
    }

    var attachmentDisabledReason: String? {
        guard uploadManager != nil else { return "Uploads are not available for this profile." }
        guard isStreaming || activeGeneration == nil else {
            return "Resume or finish the saved response before adding attachments."
        }
        guard hasValidMessageTree else {
            return "Refresh this conversation before adding attachments."
        }
        guard routingState == .authoritative else {
            return "Attachments are available after this conversation’s server routing is verified."
        }
        if let reason = targetUnavailableReason {
            return reason
        }
        return nil
    }

    func draftChanged() {
        draftTask?.cancel()
        guard !conversation.isTemporaryConversation else {
            draftTask = nil
            return
        }
        let text = draft
        draftTask = Task { [repository, conversation] in
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled else { return }
            await repository.saveDraft(text, conversationID: conversation.id)
        }
    }

    func checkpointDraft() async {
        draftTask?.cancel()
        draftTask = nil
        guard !conversation.isTemporaryConversation else { return }
        await repository.saveDraft(draft, conversationID: conversation.id)
    }
}
