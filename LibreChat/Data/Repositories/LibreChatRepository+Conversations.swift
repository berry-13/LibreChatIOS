import Foundation
import LibreChatDomain
import LibreChatProtocol
import OSLog

extension LibreChatRepository {
    func cachedConversations(limit: Int) async throws -> ConversationPage? {
        let accountID = try activeAccountID()
        return try await cache.conversations(profileID: profile.id, accountID: accountID, limit: limit)
    }

    func conversations(cursor: String? = nil, limit: Int = 25) async throws -> ConversationPage {
        let accountID = try activeAccountID()
        var query = [
            URLQueryItem(name: "limit", value: String(limit)),
            URLQueryItem(name: "isArchived", value: "false"),
            URLQueryItem(name: "sortBy", value: "updatedAt"),
            URLQueryItem(name: "sortDirection", value: "desc")
        ]
        if let cursor { query.append(URLQueryItem(name: "cursor", value: cursor)) }
        let request = APIRequest<LibreChatConversationPageDTO>(
            path: "api/convos",
            queryItems: query,
            retryPolicy: .idempotent(maximumAttempts: 2)
        )
        let askedAt = Date()
        let page = try await runtime.restClient.send(request).domainModel()
        var completeSynchronizationIDs: Set<ConversationID>?
        if cursor == nil {
            conversationSynchronizationStartedAt = askedAt
            conversationSynchronizationIDs = Set(page.conversations.map(\.id))
            nextConversationSynchronizationCursor = page.nextCursor
            if page.nextCursor == nil {
                completeSynchronizationIDs = conversationSynchronizationIDs
            }
        } else if cursor == nextConversationSynchronizationCursor,
                  var received = conversationSynchronizationIDs {
            received.formUnion(page.conversations.map(\.id))
            conversationSynchronizationIDs = received
            nextConversationSynchronizationCursor = page.nextCursor
            if page.nextCursor == nil {
                completeSynchronizationIDs = received
            }
        } else {
            conversationSynchronizationIDs = nil
            nextConversationSynchronizationCursor = nil
        }
        // Read before the next suspension: a newer refresh writes its own.
        let startedAt = conversationSynchronizationStartedAt
        try await cache.save(
            page: page,
            profileID: profile.id,
            accountID: accountID,
            completeSynchronization: false
        )
        if let completeSynchronizationIDs {
            try await cache.completeConversationSynchronization(
                profileID: profile.id,
                accountID: accountID,
                receivedIDs: completeSynchronizationIDs,
                savedBefore: startedAt
            )
            conversationSynchronizationIDs = nil
            nextConversationSynchronizationCursor = nil
        }
        return page
    }

    func archivedConversations(
        cursor: String? = nil,
        limit: Int = 25
    ) async throws -> ConversationPage {
        var query = [
            URLQueryItem(name: "limit", value: String(limit)),
            URLQueryItem(name: "isArchived", value: "true"),
            URLQueryItem(name: "sortBy", value: "updatedAt"),
            URLQueryItem(name: "sortDirection", value: "desc")
        ]
        if let cursor { query.append(URLQueryItem(name: "cursor", value: cursor)) }
        return try await runtime.restClient.send(APIRequest<LibreChatConversationPageDTO>(
            path: "api/convos",
            queryItems: query,
            retryPolicy: .idempotent(maximumAttempts: 2)
        )).domainModel()
    }

    func searchConversations(
        query: String,
        cursor: String? = nil,
        limit: Int = 25
    ) async throws -> ConversationPage {
        let trimmedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedQuery.isEmpty else {
            return ConversationPage(conversations: [], nextCursor: nil)
        }
        let request = LibreChatSearchAPI.conversations(
            matching: trimmedQuery,
            cursor: cursor,
            limit: limit
        )
        return try await runtime.restClient.send(request).domainModel()
    }

    func searchMessages(query: String) async throws -> MessageSearchPage {
        let trimmedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedQuery.isEmpty else {
            return MessageSearchPage(results: [], nextCursor: nil)
        }
        let request = LibreChatSearchAPI.messages(matching: trimmedQuery)
        return try await runtime.restClient.send(request).domainSearchPage()
    }

    /// One chat at a time, so opening a chat does not wait for the search.
    func searchSavedMessages(_ words: SearchWords) async throws -> [MessageSearchResult] {
        let accountID = try activeAccountID()
        var results: [MessageSearchResult] = []
        for conversation in try await cache.conversationsWithMessages(profileID: profile.id, accountID: accountID) {
            try Task.checkCancellation()
            guard try activeAccountID() == accountID else { return [] }
            guard !temporaryConversationIDs.contains(conversation.id) else { continue }
            results += try await cache.messages(
                matching: words, in: conversation, profileID: profile.id, accountID: accountID
            )
            if results.count >= 100 { break }
        }
        return results
    }

    func conversation(id: ConversationID) async throws -> LibreChatDomain.Conversation {
        // The conversation id is server data; passing the route as validated
        // path components keeps a hostile value ('/', '.', '..') from
        // splitting or normalizing it during chat and mutation
        // reconciliation. `path` remains the classification label.
        let request = APIRequest<ConversationDetailDTO>(
            path: "api/convos/\(id.rawValue)",
            pathComponents: ["api", "convos", id.rawValue],
            retryPolicy: .idempotent(maximumAttempts: 2)
        )
        var conversation = try await runtime.restClient.send(request).domainModel()
        // Reconciliation paths treat this as authoritative truth for the
        // requested conversation; a foreign payload must never pass.
        guard conversation.id == id else {
            throw LibreChatProtocolError.invalidResponse
        }
        if var target = conversation.target,
           let spec = target.spec,
           let startupConfiguration,
           let ephemeralAgent = TargetCatalogMapper().ephemeralAgentConfiguration(
               specName: spec,
               startup: startupConfiguration
           ) {
            target.ephemeralAgent = ephemeralAgent
            conversation.target = target
        }
        if conversation.isTemporaryConversation {
            await registerTemporaryConversation(conversation.id)
        }
        return conversation
    }

    func cachedMessages(conversationID: ConversationID) async throws -> [ChatMessage] {
        guard !temporaryConversationIDs.contains(conversationID) else { return [] }
        let accountID = try activeAccountID()
        return try await cache.messages(profileID: profile.id, accountID: accountID, conversationID: conversationID)
    }

    func messages(conversationID: ConversationID) async throws -> [ChatMessage] {
        let accountID = try activeAccountID()
        let request = APIRequest<[LibreChatMessageDTO]>(
            path: "api/messages",
            pathComponents: ["api", "messages", conversationID.rawValue],
            retryPolicy: .idempotent(maximumAttempts: 2)
        )
        let dtos = try await runtime.restClient.send(request)
        let messages = try dtos.map { dto in
                let message = try dto.domainModel(defaultConversationID: conversationID)
                guard message.conversationID == conversationID else {
                    throw DTOMapperError.invalidField("message.conversationId")
                }
                return message
            }
        if dtos.contains(where: {
            $0.isTemporary == true || ($0.isTemporary == nil && $0.expiredAt != nil)
        }) {
            await registerTemporaryConversation(conversationID)
        }
        if !temporaryConversationIDs.contains(conversationID) {
            try await cache.save(
                messages: messages,
                profileID: profile.id,
                accountID: accountID,
                conversationID: conversationID
            )
        }
        return messages
    }

    /// Creates an owned conversation fork only after reading and validating
    /// the complete authoritative source graph. The server mutation has no
    /// idempotency key, so its request is never retried; ambiguous transport
    /// or malformed success responses are surfaced as a typed lockout.
    func fork(_ request: ConversationForkRequest) async throws -> ConversationForkResult {
        guard request.profileID == profile.id else {
            throw ConversationForkError.profileMismatch
        }
        let accountID = try activeAccountID()
        guard request.accountID == accountID else {
            throw ConversationForkError.accountMismatch
        }

        let sourceConversation: Conversation
        do {
            sourceConversation = try await conversation(id: request.conversationID)
        } catch is CancellationError {
            throw CancellationError()
        } catch let error {
            if error.isUnauthorized { throw error }
            throw ConversationForkError.preflightReadFailed
        }
        guard sourceConversation.id == request.conversationID else {
            throw ConversationForkError.preflightValidation(
                .crossConversationMessage(request.targetMessageID)
            )
        }

        let sourceHistory: [ChatMessage]
        do {
            sourceHistory = try await messages(conversationID: request.conversationID)
        } catch is CancellationError {
            throw CancellationError()
        } catch let error {
            if error.isUnauthorized { throw error }
            throw ConversationForkError.preflightReadFailed
        }

        let preflight: ConversationForkPreflight
        do {
            preflight = try ConversationForkValidator.preflight(
                request: request,
                conversation: sourceConversation,
                history: sourceHistory
            )
        } catch let error as ConversationForkValidationError {
            throw ConversationForkError.preflightValidation(error)
        }

        let apiRequest: APIRequest<ConversationForkResponseDTO>
        do {
            apiRequest = try LibreChatConversationForkAPI.fork(request)
        } catch {
            // Encoding occurs before dispatch, so it is a preflight failure,
            // not an outcome-unknown mutation.
            throw ConversationForkError.preflightReadFailed
        }

        let response: ConversationForkResponseDTO
        do {
            response = try await runtime.restClient.send(apiRequest)
        } catch is CancellationError {
            throw ConversationForkError.ambiguous
        } catch let error as LibreChatProtocolError {
            if error == .unauthorized { throw error }
            if case let .httpStatus(status, _, _) = error,
               (400...499).contains(status) {
                throw error
            }
            throw ConversationForkError.ambiguous
        } catch {
            throw ConversationForkError.ambiguous
        }

        let result: ConversationForkResult
        do {
            result = try response.domainModel(for: preflight)
        } catch {
            // A 2xx with an invalid ACK is still outcome-unknown: the server
            // may have committed the fork before returning malformed data.
            throw ConversationForkError.ambiguous
        }

        try await cache.save(
            page: ConversationPage(conversations: [result.conversation]),
            profileID: profile.id,
            accountID: accountID,
            completeSynchronization: false
        )
        try await cache.save(
            messages: result.messages,
            profileID: profile.id,
            accountID: accountID,
            conversationID: result.conversation.id
        )
        return result
    }

    /// Creates one whole-conversation copy from an authoritative, nonempty
    /// source graph. LibreChat exposes no idempotency or lookup coordinate for
    /// this mutation, so any post-dispatch ambiguity is locked and never
    /// reconciled by issuing a second POST.
    func duplicate(
        _ request: ConversationDuplicationRequest
    ) async throws -> ConversationDuplicationResult {
        guard request.profileID == profile.id else {
            throw ConversationDuplicationError.profileMismatch
        }
        let accountID = try activeAccountID()
        guard request.accountID == accountID else {
            throw ConversationDuplicationError.accountMismatch
        }

        let sourceConversation: Conversation
        do {
            sourceConversation = try await conversation(id: request.conversationID)
        } catch is CancellationError {
            throw CancellationError()
        } catch let error {
            if error.isUnauthorized { throw error }
            throw ConversationDuplicationError.preflightReadFailed
        }

        let sourceHistory: [ChatMessage]
        do {
            sourceHistory = try await messages(conversationID: request.conversationID)
        } catch is CancellationError {
            throw CancellationError()
        } catch let error {
            if error.isUnauthorized { throw error }
            throw ConversationDuplicationError.preflightReadFailed
        }

        let preflight: ConversationDuplicationPreflight
        do {
            preflight = try ConversationDuplicationValidator.preflight(
                request: request,
                conversation: sourceConversation,
                history: sourceHistory
            )
        } catch let error as ConversationDuplicationValidationError {
            throw ConversationDuplicationError.preflightValidation(error)
        }

        let apiRequest: APIRequest<ConversationDuplicationResponseDTO>
        do {
            apiRequest = try LibreChatConversationDuplicationAPI.duplicate(request)
        } catch {
            throw ConversationDuplicationError.preflightReadFailed
        }

        let response: ConversationDuplicationResponseDTO
        do {
            response = try await runtime.restClient.send(apiRequest)
        } catch is CancellationError {
            throw ConversationDuplicationError.ambiguous
        } catch let error as LibreChatProtocolError {
            if error == .unauthorized { throw error }
            if case let .httpStatus(status, _, _) = error,
               (400...499).contains(status) {
                throw error
            }
            throw ConversationDuplicationError.ambiguous
        } catch {
            throw ConversationDuplicationError.ambiguous
        }

        let result: ConversationDuplicationResult
        do {
            result = try response.domainModel(for: preflight)
        } catch {
            throw ConversationDuplicationError.ambiguous
        }

        do {
            try await cache.save(
                page: ConversationPage(conversations: [result.conversation]),
                profileID: profile.id,
                accountID: accountID,
                completeSynchronization: false
            )
            try await cache.save(
                messages: result.messages,
                profileID: profile.id,
                accountID: accountID,
                conversationID: result.conversation.id
            )
        } catch {
            // A validated response proves server creation. Local cache failure
            // must not turn it into a retryable or ambiguous UI outcome.
            AppLog.persistence.error("Conversation copy cache persistence failed after authoritative creation.")
        }
        return result
    }

    func createConversation(title: String, target: ConversationTarget) async throws -> LibreChatDomain.Conversation {
        try await createConversation(title: title, target: target, isTemporary: false)
    }

    func createConversation(
        title: String,
        target: ConversationTarget,
        isTemporary: Bool
    ) async throws -> LibreChatDomain.Conversation {
        let conversation = LibreChatDomain.Conversation(
            id: ConversationID(localDraftID: UUID()),
            title: title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "New chat" : title,
            model: target.model,
            updatedAt: Date(),
            target: target,
            isTemporary: isTemporary
        )
        if isTemporary {
            await registerTemporaryConversation(conversation.id)
        }
        return conversation
    }

    func draft(conversationID: ConversationID) async -> String {
        guard !temporaryConversationIDs.contains(conversationID) else { return "" }
        guard let accountID else { return "" }
        return (try? await cache.draft(profileID: profile.id, accountID: accountID, conversationID: conversationID)) ?? ""
    }

    func saveDraft(_ text: String, conversationID: ConversationID, accountID: AccountID) async {
        guard !temporaryConversationIDs.contains(conversationID) else { return }
        // A chat left open by the account before must not write into this one.
        guard self.accountID == accountID, !deletedConversationIDs.contains(conversationID) else { return }
        try? await cache.saveDraft(text, profileID: profile.id, accountID: accountID, conversationID: conversationID)
    }
}

extension LibreChatRepository {
    /// The file IDs the conversation leaves out of its later turns.
    func excludedFileIDs(conversationID: ConversationID) async throws -> Set<String> {
        _ = try activeAccountID()
        return try await Set(runtime.restClient.send(
            LibreChatFileExclusionAPI.read(conversationID: conversationID)
        ).excludedFiles)
    }

    /// Leaves a file out (`true`) or takes it back in; returns the stored list.
    func setFileExcluded(
        _ fileID: String,
        excluded: Bool,
        conversationID: ConversationID
    ) async throws -> Set<String> {
        _ = try activeAccountID()
        return try await Set(runtime.restClient.send(
            LibreChatFileExclusionAPI.set(conversationID: conversationID, fileIDs: [fileID], excluded: excluded)
        ).excludedFiles)
    }
}

extension LibreChatRepository {
    func playgroundState(conversationID: ConversationID) async throws -> PlaygroundStateDTO {
        _ = try activeAccountID()
        return try await runtime.restClient.send(LibreChatPlaygroundAPI.state(conversationID: conversationID))
    }

    /// Inserts the message and returns its ID. The caller reloads the history,
    /// which the server re-parented.
    func insertPlaygroundMessage(
        _ change: PlaygroundInsertDTO,
        conversationID: ConversationID
    ) async throws -> MessageID {
        _ = try activeAccountID()
        let result = try await runtime.restClient.send(
            LibreChatPlaygroundAPI.insert(conversationID: conversationID, change: change)
        )
        return MessageID(rawValue: result.messageId)
    }

    func subagentThreads(conversationID: ConversationID) async throws -> ParentSubagentIndexDTO {
        _ = try activeAccountID()
        return try await runtime.restClient.send(LibreChatSessionActivityAPI.subagents(conversationID: conversationID))
    }

    /// One page of a subagent thread's messages, oldest first.
    func subagentThreadMessages(
        conversationID: ConversationID,
        threadID: String,
        cursor: String?
    ) async throws -> (messages: [ChatMessage], earlier: String?) {
        _ = try activeAccountID()
        let page = try await runtime.restClient.send(
            LibreChatSessionActivityAPI.threadMessages(conversationID: conversationID, threadID: threadID, cursor: cursor)
        )
        let thread = ConversationID(rawValue: threadID)
        return (page.messages.compactMap { try? $0.domainModel(defaultConversationID: thread) }, page.earlier)
    }

    func backgroundTasks(conversationID: ConversationID) async throws -> BackgroundTaskIndexDTO {
        _ = try activeAccountID()
        return try await runtime.restClient.send(LibreChatSessionActivityAPI.backgroundTasks(conversationID: conversationID))
    }

    func cancelBackgroundTasks(
        conversationID: ConversationID,
        taskIDs: [String]?
    ) async throws -> BackgroundTaskCancelResponseDTO {
        _ = try activeAccountID()
        return try await runtime.restClient.send(
            LibreChatSessionActivityAPI.cancelBackgroundTasks(conversationID: conversationID, taskIDs: taskIDs)
        )
    }

    /// Asks the running response to compact its context at its next model boundary.
    func queueCompaction(conversationID: ConversationID, generationCreatedAt: Int64) async throws {
        _ = try activeAccountID()
        _ = try await runtime.restClient.send(
            LibreChatCompactionAPI.queue(conversationID: conversationID, generationCreatedAt: generationCreatedAt)
        )
    }
}
