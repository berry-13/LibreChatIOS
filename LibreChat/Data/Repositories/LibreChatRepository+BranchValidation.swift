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
                "This chat did not load correctly. Close and refresh the chat, then edit it."
            )
        }
        let tree = MessageTree(messages: history)
        guard tree.isStructurallyValid else {
            throw LibreChatProtocolError.unsupported(
                "This chat did not load completely. Close and refresh the chat, then edit it."
            )
        }
        guard let selection = tree.siblings(containing: sourceUserMessageID) else {
            throw LibreChatProtocolError.unsupported(
                "This message has changed. Close and refresh the chat, then edit it."
            )
        }
        let source = selection.selectedMessage
        guard source.conversationID == conversationID,
              case .user = source.author else {
            throw LibreChatProtocolError.unsupported(
                "Only messages you have sent can be edited and sent again."
            )
        }
        guard source.isUnfinished != true else {
            throw LibreChatProtocolError.unsupported(
                "This message is not complete, so it cannot be edited and sent again."
            )
        }
        guard !source.rawPlainText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw LibreChatProtocolError.unsupported(
                "An empty message cannot be edited and sent again."
            )
        }
        guard source.citationAttachments.isEmpty,
              source.artifactCatalog.isEmpty,
              source.manualSkills?.isEmpty ?? true,
              source.quotes?.isEmpty ?? true else {
            throw LibreChatProtocolError.unsupported(
                "Only messages with plain text can be edited and sent again in the app."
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
                "Only messages with plain text can be edited and sent again in the app."
            )
        }
        if let sourceEndpoint = source.endpoint,
           let targetEndpoint = target?.endpoint,
           sourceEndpoint != targetEndpoint {
            throw LibreChatProtocolError.unsupported(
                "This message was sent with settings the app cannot repeat. Copy its text into a new message instead."
            )
        }
        // Ordinary GET /api/messages rows commonly omit routing fields on
        // user turns. A nil source value therefore carries no conflicting
        // replay evidence; the current conversation target remains the only
        // routing configuration sent by this text-only action.
        if let sourceModel = source.model,
           sourceModel != target?.model {
            throw LibreChatProtocolError.unsupported(
                "This message was sent with settings the app cannot repeat. Copy its text into a new message instead."
            )
        }
        return selection.parentMessageID
    }

    struct ResponseRegenerationSelection: Sendable {
        let parentMessageID: MessageID?
    }

    /// Validates response regeneration against an exact authoritative
    /// user→assistant edge.  This intentionally supports only a source
    /// with plain text; the server does not read the target. Its files, Skills
    /// and quotes are sent again only when the caller supplies the same ones.
    func responseRegenerationSelection(
        sourceUserMessageID: MessageID,
        targetAssistantMessageID: MessageID,
        conversationID: ConversationID,
        history: [ChatMessage],
        target: ConversationTarget?,
        expected request: ChatRequest
    ) throws -> ResponseRegenerationSelection {
        guard !history.isEmpty,
              history.allSatisfy({ $0.conversationID == conversationID }) else {
            throw LibreChatProtocolError.unsupported(
                "This chat did not load correctly. Close and refresh the chat, then try again."
            )
        }
        let tree = MessageTree(messages: history)
        guard tree.isStructurallyValid,
              let source = history.first(where: { $0.id == sourceUserMessageID }),
              let assistant = history.first(where: { $0.id == targetAssistantMessageID }) else {
            throw LibreChatProtocolError.unsupported(
                "This reply has changed. Close and refresh the chat, then try again."
            )
        }
        guard case .user = source.author,
              source.isUnfinished != true,
              assistant.canBeRegenerated,
              let assistantSelection = tree.siblings(containing: targetAssistantMessageID),
              assistantSelection.parentMessageID == sourceUserMessageID else {
            throw LibreChatProtocolError.unsupported(
                "Only a finished reply to one of your messages can be written again."
            )
        }
        guard let sourceText = source.questionText,
              !sourceText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              source.rawPlainText == sourceText,
              source.editableTextCatalog.count == 1,
              source.editableTextCatalog[0].location == .primaryText,
              source.editableTextCatalog[0].text == sourceText,
              source.citationAttachments.isEmpty,
              source.artifactCatalog.isEmpty,
              !Self.containsReservedPromptMarkup(sourceText, messageID: source.id) else {
            throw LibreChatProtocolError.unsupported(
                "Only replies to messages with plain text can be written again in the app."
            )
        }
        guard sourceText == request.text,
              source.files.map(\.id) == request.attachments.map(\.id),
              (source.manualSkills ?? []) == request.manualSkills,
              (source.quotes ?? []) == request.quotes else {
            throw LibreChatProtocolError.unsupported(
                "This chat has changed. Close and refresh the chat, then try again."
            )
        }
        if let sourceEndpoint = source.endpoint,
           sourceEndpoint != target?.endpoint,
           !sourceEndpoint.isEmpty {
            throw LibreChatProtocolError.unsupported(
                "This reply was made with settings the app cannot repeat. Send your question again instead."
            )
        }
        if let assistantEndpoint = assistant.endpoint,
           assistantEndpoint != target?.endpoint,
           !assistantEndpoint.isEmpty {
            throw LibreChatProtocolError.unsupported(
                "This reply was made with settings the app cannot repeat. Send your question again instead."
            )
        }
        if let sourceModel = source.model,
           sourceModel != target?.model,
           !sourceModel.isEmpty {
            throw LibreChatProtocolError.unsupported(
                "This reply was made with settings the app cannot repeat. Send your question again instead."
            )
        }
        if let assistantModel = assistant.model,
           assistantModel != target?.model,
           !assistantModel.isEmpty {
            throw LibreChatProtocolError.unsupported(
                "This reply was made with settings the app cannot repeat. Send your question again instead."
            )
        }
        guard let sourceSelection = tree.siblings(containing: sourceUserMessageID) else {
            throw LibreChatProtocolError.unsupported(
                "This chat did not load completely. Close and refresh the chat, then try again."
            )
        }
        return ResponseRegenerationSelection(
            parentMessageID: sourceSelection.parentMessageID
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
                "Wait until the current reply is finished, or stop it, then try again."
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
            if case .httpStatus(404, _, _) = error { throw Self.serverTooOld }
            throw LibreChatProtocolError.unsupported(
                "Could not check whether a reply is still running in this chat. Try again in a moment."
            )
        } catch {
            throw LibreChatProtocolError.unsupported(
                "Could not check whether a reply is still running in this chat. Try again in a moment."
            )
        }
        // Right after a start nothing has been sent yet, so this answer is the
        // first one that tells which protocol the server speaks.
        guard status.generationProtocolVersion == Self.generationProtocolVersion else {
            throw Self.serverTooOld
        }
        guard !status.active else {
            throw LibreChatProtocolError.unsupported(
                "Wait until the current reply is finished, or stop it, then try again."
            )
        }
        return status.createdAt
    }

    private static let serverTooOld = LibreChatProtocolError.unsupported(
        "This server is too old for this. Ask its owner to update LibreChat, or send your question again as a new message."
    )
}
