import Foundation
import LibreChatDomain
import LibreChatProtocol

extension LibreChatRepository {
    /// Validates a prompt-edit source against the exact authoritative graph
    /// and returns its normalized direct parent.  In particular, this never
    /// uses a flat-history tail or conversation metadata as a branch anchor.
    func promptEditParent(
        sourceUserMessageID: MessageID,
        conversationID: ConversationID,
        history: [ChatMessage],
        target: ConversationTarget?
    ) throws -> MessageID? {
        guard !history.isEmpty,
              history.allSatisfy({ $0.conversationID == conversationID }) else {
            throw LibreChatProtocolError.unsupported(
                "The conversation history contains messages from another conversation. Refresh before editing a prompt."
            )
        }
        let tree = MessageTree(messages: history)
        guard tree.isStructurallyValid else {
            throw LibreChatProtocolError.unsupported(
                "The conversation message graph is invalid; refresh it before editing a prompt."
            )
        }
        guard let selection = tree.siblings(containing: sourceUserMessageID) else {
            throw LibreChatProtocolError.unsupported(
                "The selected prompt is stale or is not part of this conversation. Refresh before editing it."
            )
        }
        let source = selection.selectedMessage
        guard source.conversationID == conversationID,
              case .user = source.author else {
            throw LibreChatProtocolError.unsupported(
                "Only a confirmed user prompt can be edited and resubmitted."
            )
        }
        guard source.isUnfinished != true else {
            throw LibreChatProtocolError.unsupported(
                "An unfinished prompt cannot be edited and resubmitted."
            )
        }
        guard !source.rawPlainText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw LibreChatProtocolError.unsupported(
                "An empty prompt cannot be edited and resubmitted."
            )
        }
        guard source.citationAttachments.isEmpty,
              source.artifactCatalog.isEmpty,
              source.manualSkills?.isEmpty ?? true,
              source.quotes?.isEmpty ?? true else {
            throw LibreChatProtocolError.unsupported(
                "Only plain text prompts can be edited and resubmitted by this client."
            )
        }
        // Reconstructing `rawPlainText` from multiple rendered parts would
        // lose the exact PUT/GET coordinate LibreChat persisted. Require one
        // authoritative legacy `text` slot, and require its value to be the
        // complete source text. This also excludes reasoning/structured
        // content and legacy cache rows that have no exact editable catalog.
        guard source.content.count == 1,
              case let .text(sourceText) = source.content[0],
              source.editableTextCatalog.count == 1,
              case .primaryText = source.editableTextCatalog[0].location,
              source.editableTextCatalog[0].text == sourceText,
              source.rawPlainText == sourceText,
              !Self.containsReservedPromptMarkup(sourceText, messageID: source.id) else {
            throw LibreChatProtocolError.unsupported(
                "Only one unmarked, authoritative plain-text prompt can be edited and resubmitted."
            )
        }
        if let sourceEndpoint = source.endpoint,
           let targetEndpoint = target?.endpoint,
           sourceEndpoint != targetEndpoint {
            throw LibreChatProtocolError.unsupported(
                "The selected prompt uses configuration that cannot be replayed safely."
            )
        }
        // Ordinary GET /api/messages rows commonly omit routing fields on
        // user turns. A nil source value therefore carries no conflicting
        // replay evidence; the current conversation target remains the only
        // routing configuration sent by this text-only action.
        if let sourceModel = source.model,
           sourceModel != target?.model {
            throw LibreChatProtocolError.unsupported(
                "The selected prompt uses configuration that cannot be replayed safely."
            )
        }
        return selection.parentMessageID
    }

    struct ResponseRegenerationSelection: Sendable {
        let parentMessageID: MessageID?
        let sourceText: String
    }

    /// Validates response regeneration against an exact authoritative
    /// user→assistant edge.  This intentionally supports only a plain-text
    /// source and plain-text assistant target. Persisted manual Skill names
    /// may be replayed only when the caller supplies the exact same list and
    /// fresh policy validation has already succeeded above.
    func responseRegenerationSelection(
        sourceUserMessageID: MessageID,
        targetAssistantMessageID: MessageID,
        conversationID: ConversationID,
        history: [ChatMessage],
        target: ConversationTarget?,
        expectedManualSkills: [String]
    ) throws -> ResponseRegenerationSelection {
        guard !history.isEmpty,
              history.allSatisfy({ $0.conversationID == conversationID }) else {
            throw LibreChatProtocolError.unsupported(
                "The conversation history contains messages from another conversation. Refresh before regenerating."
            )
        }
        let tree = MessageTree(messages: history)
        guard tree.isStructurallyValid,
              let source = history.first(where: { $0.id == sourceUserMessageID }),
              let assistant = history.first(where: { $0.id == targetAssistantMessageID }) else {
            throw LibreChatProtocolError.unsupported(
                "The selected response is stale or is not part of this conversation. Refresh before regenerating."
            )
        }
        guard case .user = source.author,
              case .assistant = assistant.author,
              source.isUnfinished != true,
              assistant.isUnfinished != true,
              assistant.finishReason?.lowercased() != "error",
              let assistantSelection = tree.siblings(containing: targetAssistantMessageID),
              assistantSelection.parentMessageID == sourceUserMessageID else {
            throw LibreChatProtocolError.unsupported(
                "The selected response is not a finished direct child of the selected user prompt."
            )
        }
        guard source.content.count == 1,
              case let .text(sourceText) = source.content[0],
              !sourceText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              source.rawPlainText == sourceText,
              source.editableTextCatalog.count == 1,
              source.editableTextCatalog[0].location == .primaryText,
              source.editableTextCatalog[0].text == sourceText,
              source.citationAttachments.isEmpty,
              source.artifactCatalog.isEmpty,
              (source.manualSkills ?? []) == expectedManualSkills,
              source.quotes?.isEmpty ?? true,
              !Self.containsReservedPromptMarkup(sourceText, messageID: source.id) else {
            throw LibreChatProtocolError.unsupported(
                "Only one unmarked, authoritative plain-text prompt can be regenerated."
            )
        }
        guard assistant.content.allSatisfy({
            if case .text = $0 { return true }
            return false
        }),
              !assistant.content.isEmpty,
              assistant.citationAttachments.isEmpty,
              assistant.artifactCatalog.isEmpty,
              assistant.manualSkills?.isEmpty ?? true,
              assistant.quotes?.isEmpty ?? true else {
            throw LibreChatProtocolError.unsupported(
                "Only a plain-text assistant response can be regenerated by this client."
            )
        }
        if let sourceEndpoint = source.endpoint,
           sourceEndpoint != target?.endpoint,
           !sourceEndpoint.isEmpty {
            throw LibreChatProtocolError.unsupported(
                "The selected response uses configuration that cannot be replayed safely."
            )
        }
        if let assistantEndpoint = assistant.endpoint,
           assistantEndpoint != target?.endpoint,
           !assistantEndpoint.isEmpty {
            throw LibreChatProtocolError.unsupported(
                "The selected response uses configuration that cannot be replayed safely."
            )
        }
        if let sourceModel = source.model,
           sourceModel != target?.model,
           !sourceModel.isEmpty {
            throw LibreChatProtocolError.unsupported(
                "The selected response uses configuration that cannot be replayed safely."
            )
        }
        if let assistantModel = assistant.model,
           assistantModel != target?.model,
           !assistantModel.isEmpty {
            throw LibreChatProtocolError.unsupported(
                "The selected response uses configuration that cannot be replayed safely."
            )
        }
        guard let sourceSelection = tree.siblings(containing: sourceUserMessageID) else {
            throw LibreChatProtocolError.unsupported(
                "The selected prompt is not attached to a valid branch. Refresh before regenerating."
            )
        }
        return ResponseRegenerationSelection(
            parentMessageID: sourceSelection.parentMessageID,
            sourceText: sourceText
        )
    }

    /// A new prompt must not race an in-flight generation or a pending
    /// human/tool interaction in the same conversation.  Local checkpoints
    /// are authoritative enough to fail closed without making an additional
    /// start request or guessing from the history tail.
    func rejectActiveGeneration(for conversationID: ConversationID) async throws -> Int64? {
        let inMemoryActive = latestSnapshots.values.contains {
            $0.handle.conversationID == conversationID && !$0.state.isTerminal
        }
        let accountID = try activeAccountID()
        let persistedActive = try await cache.recoverableGenerations(
            profileID: profile.id,
            accountID: accountID
        ).contains {
            $0.handle.conversationID == conversationID && !$0.state.isTerminal
        }
        guard !inMemoryActive, !persistedActive else {
            throw LibreChatProtocolError.unsupported(
                "Finish or resolve the active generation before editing or regenerating a branch."
            )
        }

        // LibreChat has no atomic 'expect idle' mutation fence. This
        // authoritative v2 preflight closes the known cross-client race as
        // far as possible; a generation that starts after this read is still
        // handled by the normal replaced/predecessor-mismatch winner proof.
        let status: GenerationStatusDTO
        do {
            status = try await generationStatus(
                conversationID: conversationID,
                protocolVersion: Self.generationProtocolVersion
            )
        } catch let error as LibreChatProtocolError {
            if error.isUnauthorized { throw error }
            throw LibreChatProtocolError.unsupported(
                "LibreChat could not verify that the conversation is idle. Try again before editing or regenerating."
            )
        } catch {
            throw LibreChatProtocolError.unsupported(
                "LibreChat could not verify that the conversation is idle. Try again before editing or regenerating."
            )
        }
        guard status.generationProtocolVersion == Self.generationProtocolVersion,
              !status.active else {
            throw LibreChatProtocolError.unsupported(
                "Finish or resolve the active generation before editing or regenerating a branch."
            )
        }
        return status.createdAt
    }
}
