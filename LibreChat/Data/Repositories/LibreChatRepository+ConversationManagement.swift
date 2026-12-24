import Foundation
import LibreChatDomain
import LibreChatProtocol

extension LibreChatRepository {
    func delete(id: ConversationID) async throws {
        let accountID = try activeAccountID()
        if id.isLocalDraft {
            try await cache.deleteConversation(
                profileID: profile.id,
                accountID: accountID,
                conversationID: id
            )
            return
        }
        let payload = DeleteConversationRequest(conversationID: id.rawValue)
        let request = try APIRequest<EmptyResponse>(
            method: .delete,
            path: "api/convos",
            body: try JSONEncoder().encode(DeleteConversationEnvelope(arg: payload)),
            retryPolicy: .never
        )
        do {
            _ = try await runtime.restClient.send(request)
        } catch {
            let deletionError = error
            if let protocolError = error as? LibreChatProtocolError,
               case .httpStatus(404, _, _) = protocolError {
                try await cache.deleteConversation(
                    profileID: profile.id,
                    accountID: accountID,
                    conversationID: id
                )
                return
            }
            guard Self.isAmbiguousDeletionFailure(error) else { throw error }
            do {
                let existenceRequest = APIRequest<LibreChatConversationDTO>(
                    path: "api/convos/\(id.rawValue)",
                    pathComponents: ["api", "convos", id.rawValue],
                    retryPolicy: .idempotent(maximumAttempts: 2)
                )
                _ = try await runtime.restClient.send(existenceRequest)
            } catch let reconciliationError as LibreChatProtocolError {
                if case .httpStatus(404, _, _) = reconciliationError {
                    try await cache.deleteConversation(
                        profileID: profile.id,
                        accountID: accountID,
                        conversationID: id
                    )
                    return
                }
                if case .unauthorized = reconciliationError {
                    throw reconciliationError
                }
                throw LibreChatProtocolError.unsupported(
                    "LibreChat may have deleted this conversation, but the app could not confirm the result. Refresh before trying again."
                )
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                throw LibreChatProtocolError.unsupported(
                    "LibreChat may have deleted this conversation, but the app could not confirm the result. Refresh before trying again."
                )
            }
            throw deletionError
        }
        try await cache.deleteConversation(profileID: profile.id, accountID: accountID, conversationID: id)
    }

    func rename(id: ConversationID, title: String) async throws -> LibreChatDomain.Conversation {
        let accountID = try activeAccountID()
        let conversation = try await performConversationMutation(
            id: id,
            request: try LibreChatConversationManagementAPI.rename(conversationID: id, title: title),
            matches: { $0.title == title }
        )
        try await cache.save(
            page: ConversationPage(conversations: [conversation]),
            profileID: profile.id,
            accountID: accountID,
            completeSynchronization: false
        )
        return conversation
    }

    func archive(
        id: ConversationID,
        isArchived: Bool
    ) async throws -> LibreChatDomain.Conversation {
        let accountID = try activeAccountID()
        let conversation = try await performConversationMutation(
            id: id,
            request: try LibreChatConversationManagementAPI.archive(
                conversationID: id,
                isArchived: isArchived
            ),
            matches: { $0.isArchived == isArchived }
        )
        if isArchived {
            try await cache.removeConversationFromActiveList(
                profileID: profile.id,
                accountID: accountID,
                conversationID: id
            )
        } else {
            try await cache.save(
                page: ConversationPage(conversations: [conversation]),
                profileID: profile.id,
                accountID: accountID,
                completeSynchronization: false
            )
        }
        return conversation
    }

    func pin(id: ConversationID, pinned: Bool) async throws -> LibreChatDomain.Conversation {
        let accountID = try activeAccountID()
        let conversation = try await performConversationMutation(
            id: id,
            request: try LibreChatConversationManagementAPI.pin(conversationID: id, pinned: pinned),
            matches: { $0.pinned == pinned }
        )
        try await cache.save(
            page: ConversationPage(conversations: [conversation]),
            profileID: profile.id,
            accountID: accountID,
            completeSynchronization: false
        )
        return conversation
    }

    func conversationTags() async throws -> [ConversationTag] {
        try await runtime.restClient
            .send(LibreChatConversationTagsAPI.list())
            .domainModels()
    }

    func bookmarkedConversations(
        tag: String,
        cursor: String? = nil,
        limit: Int = 25
    ) async throws -> ConversationPage {
        var query = [
            URLQueryItem(name: "limit", value: String(limit)),
            URLQueryItem(name: "isArchived", value: "false"),
            URLQueryItem(name: "sortBy", value: "updatedAt"),
            URLQueryItem(name: "sortDirection", value: "desc"),
            URLQueryItem(name: "tags", value: tag)
        ]
        if let cursor { query.append(URLQueryItem(name: "cursor", value: cursor)) }
        // Capture the owning account BEFORE dispatch: a same-profile account
        // replacement during the request must not receive A's conversations
        // into B's cache namespace.
        let accountID = try activeAccountID()
        let page = try await runtime.restClient.send(APIRequest<LibreChatConversationPageDTO>(
            path: "api/convos",
            queryItems: query,
            retryPolicy: .idempotent(maximumAttempts: 2)
        )).domainModel()
        guard try activeAccountID() == accountID else {
            throw LibreChatProtocolError.invalidResponse
        }
        try await cache.save(
            page: page,
            profileID: profile.id,
            accountID: accountID,
            completeSynchronization: false
        )
        return page
    }

    func createConversationTag(_ input: CreateConversationTagInput) async throws -> ConversationTag {
        let request = try LibreChatConversationTagsAPI.create(input)
        do {
            return try await runtime.restClient.send(request).domainModel()
        } catch {
            let originalError = error
            guard Self.isAmbiguousConversationMutationFailure(error) else { throw error }
            let authoritative = try await tagsAfterAmbiguousMutation()
            if let tag = authoritative.first(where: { $0.tag == input.tag }) {
                return tag
            }
            throw originalError
        }
    }

    func updateConversationTag(
        named tag: String,
        input: UpdateConversationTagInput
    ) async throws -> ConversationTag {
        let request = try LibreChatConversationTagsAPI.update(named: tag, input: input)
        do {
            let updated = try await runtime.restClient.send(request).domainModel()
            // A stale or foreign 2xx payload must never replace the edited
            // tag: the echoed name must equal the requested resulting name
            // and honor any supplied fields.
            let desiredName = input.tag ?? tag
            let descriptionMatches = input.description.map { updated.description == $0 } ?? true
            let positionMatches = input.position.map { updated.position == $0 } ?? true
            guard updated.tag == desiredName, descriptionMatches, positionMatches else {
                throw LibreChatProtocolError.invalidResponse
            }
            return updated
        } catch {
            let originalError = error
            guard Self.isAmbiguousConversationMutationFailure(error) else { throw error }
            let desiredName = input.tag ?? tag
            let authoritative = try await tagsAfterAmbiguousMutation()
            guard let candidate = authoritative.first(where: { $0.tag == desiredName }) else {
                throw originalError
            }
            let descriptionMatches = input.description.map { candidate.description == $0 } ?? true
            let positionMatches = input.position.map { candidate.position == $0 } ?? true
            guard descriptionMatches, positionMatches else { throw originalError }
            return candidate
        }
    }

    func deleteConversationTag(named tag: String) async throws -> ConversationTag {
        // A read-before-delete retains the exact directory record so an
        // ambiguous DELETE can return only after a subsequent list proves the
        // name is gone. The non-idempotent request itself is never replayed.
        let prior = try await conversationTags().first { $0.tag == tag }
        let request = try LibreChatConversationTagsAPI.delete(named: tag)
        do {
            return try await runtime.restClient.send(request).domainModel()
        } catch {
            let originalError = error
            guard Self.isAmbiguousConversationMutationFailure(error) else { throw error }
            let authoritative = try await tagsAfterAmbiguousMutation()
            if !authoritative.contains(where: { $0.tag == tag }), let prior {
                return prior
            }
            throw originalError
        }
    }

    func replaceConversationTags(
        conversationID: ConversationID,
        tags: [String]
    ) async throws -> [String] {
        let request = try LibreChatConversationTagsAPI.replace(
            conversationID: conversationID,
            tags: tags
        )
        let finalTags: [String]
        do {
            finalTags = try await runtime.restClient.send(request).domainModel()
        } catch {
            let originalError = error
            guard Self.isAmbiguousConversationMutationFailure(error) else { throw error }
            let authoritative: LibreChatDomain.Conversation
            do {
                authoritative = try await conversation(id: conversationID)
            } catch let reconciliationError as LibreChatProtocolError {
                if case .unauthorized = reconciliationError { throw reconciliationError }
                throw Self.tagMutationRefreshBeforeRetryError
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                throw Self.tagMutationRefreshBeforeRetryError
            }
            let desired = Self.deduplicatedTags(tags)
            guard authoritative.tags == desired else { throw originalError }
            finalTags = desired
        }
        let accountID = try activeAccountID()
        try await cache.updateConversationTags(
            finalTags,
            profileID: profile.id,
            accountID: accountID,
            conversationID: conversationID
        )
        return finalTags
    }

    private func performConversationMutation(
        id: ConversationID,
        request: APIRequest<LibreChatConversationDTO>,
        matches: @escaping (LibreChatDomain.Conversation) -> Bool
    ) async throws -> LibreChatDomain.Conversation {
        do {
            let conversation = try await runtime.restClient.send(request).domainModel()
            // A 2xx body carrying another conversation or pre-mutation
            // state must never be returned as a completed mutation.
            guard conversation.id == id, matches(conversation) else {
                throw LibreChatProtocolError.invalidResponse
            }
            return conversation
        } catch {
            let mutationError = error
            guard Self.isAmbiguousConversationMutationFailure(error) else { throw error }
            return try await reconcileConversationMutation(
                id: id,
                originalError: mutationError,
                matches: matches
            )
        }
    }

    private func reconcileConversationMutation(
        id: ConversationID,
        originalError: Error,
        matches: (LibreChatDomain.Conversation) -> Bool
    ) async throws -> LibreChatDomain.Conversation {
        let authoritative: LibreChatDomain.Conversation
        do {
            authoritative = try await conversation(id: id)
        } catch let error as LibreChatProtocolError {
            if case .unauthorized = error {
                throw error
            }
            throw Self.refreshBeforeRetryError
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw Self.refreshBeforeRetryError
        }

        let accountID = try activeAccountID()
        let mutationConfirmed = matches(authoritative)
        if mutationConfirmed, authoritative.isArchived == true {
            try await cache.removeConversationFromActiveList(
                profileID: profile.id,
                accountID: accountID,
                conversationID: authoritative.id
            )
        } else {
            try await cache.save(
                page: ConversationPage(conversations: [authoritative]),
                profileID: profile.id,
                accountID: accountID,
                completeSynchronization: false
            )
        }
        guard mutationConfirmed else { throw originalError }
        return authoritative
    }

    private static let refreshBeforeRetryError = LibreChatProtocolError.unsupported(
        "The conversation mutation could not be confirmed. Refresh before trying again."
    )

    private static let tagMutationRefreshBeforeRetryError = LibreChatProtocolError.unsupported(
        "The bookmark change could not be confirmed. Refresh before trying again."
    )

    private func tagsAfterAmbiguousMutation() async throws -> [ConversationTag] {
        do {
            return try await conversationTags()
        } catch let error as LibreChatProtocolError {
            if case .unauthorized = error { throw error }
            throw Self.tagMutationRefreshBeforeRetryError
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw Self.tagMutationRefreshBeforeRetryError
        }
    }

    private static func deduplicatedTags(_ tags: [String]) -> [String] {
        var seen = Set<String>()
        return tags.filter { seen.insert($0).inserted }
    }

    private static func isAmbiguousConversationMutationFailure(_ error: Error) -> Bool {
        guard let protocolError = error as? LibreChatProtocolError else { return false }
        switch protocolError {
        case .transport:
            return true
        case let .httpStatus(status, _, _):
            return status >= 500
        default:
            return false
        }
    }

    private static func isAmbiguousDeletionFailure(_ error: Error) -> Bool {
        guard let protocolError = error as? LibreChatProtocolError else { return false }
        switch protocolError {
        case .transport:
            return true
        case let .httpStatus(status, _, _):
            return status >= 500
        default:
            return false
        }
    }
}

extension LibreChatRepository {
    /// Starts checking a JSON or ZIP export. Nil when the server has no
    /// background imports, so the caller sends it to the older route.
    func inspectConversationExport(fileData: Data, filename: String) async throws -> ConversationImportJob? {
        _ = try activeAccountID()
        let request = try LibreChatConversationImportAPI.inspect(fileData: fileData, filename: filename)
        do {
            return try await runtime.restClient.send(request)
        } catch let LibreChatProtocolError.httpStatus(status, _, _) where status == 404 || status == 405 {
            return nil
        }
    }

    /// The account's current import, which can outlive the screen that began it.
    func conversationImportJob() async throws -> ConversationImportJob? {
        _ = try activeAccountID()
        return try await runtime.restClient.send(LibreChatConversationImportAPI.status()).job
    }

    func updateConversationImport(jobID: String, action: String) async throws -> ConversationImportJob? {
        _ = try activeAccountID()
        let request = try LibreChatConversationImportAPI.update(jobID: jobID, action: action)
        return try await runtime.restClient.send(request).job
    }

    /// Imports the conversations in one JSON export. The server returns no
    /// conversations, so callers reload their lists afterwards.
    func importConversations(fileData: Data, filename: String) async throws {
        _ = try activeAccountID()
        let request = try LibreChatConversationImportAPI.importConversations(
            fileData: fileData,
            filename: filename
        )
        _ = try await runtime.restClient.send(request)
    }
}

extension LibreChatRepository {
    func archiveAllConversations() async throws {
        _ = try activeAccountID()
        _ = try await runtime.restClient.send(LibreChatConversationBulkAPI.archiveAll())
    }

    func deleteAllConversations() async throws {
        let accountID = try activeAccountID()
        _ = try await runtime.restClient.send(LibreChatConversationBulkAPI.deleteAll())
        // Same local cleanup as deleting one chat: messages, drafts, queued
        // follow-ups, recovery records and staged uploads.
        try await cache.deleteAllConversations(profileID: profile.id, accountID: accountID)
    }

    func markConversationSeen(_ conversation: LibreChatDomain.Conversation) async throws -> Bool {
        let accountID = try activeAccountID()
        let modified = try await runtime.restClient.send(
            LibreChatConversationReadStateAPI.markSeen(
                conversationID: conversation.id,
                lastResponseAt: conversation.lastResponseAt
            )
        ).modified
        if modified, let reply = conversation.lastResponseAt {
            try await cache.updateConversationReadState(
                .seen(reply: reply),
                profileID: profile.id,
                accountID: accountID,
                conversationID: conversation.id
            )
        }
        return modified
    }

    func markConversationUnread(
        _ conversation: LibreChatDomain.Conversation
    ) async throws -> LibreChatDomain.Conversation {
        let accountID = try activeAccountID()
        let result = try await runtime.restClient.send(
            LibreChatConversationReadStateAPI.markUnread(conversationID: conversation.id)
        )
        var flagged = conversation
        flagged.lastSeenAt = nil
        if let stamp = result.responseDate {
            if let known = conversation.lastResponseAt {
                // A reply saved elsewhere since the row was read: adopt its
                // stamp only together with its own message, or the chat could
                // acknowledge it while showing the older reply.
                if abs(stamp.timeIntervalSince(known)) >= 0.001,
                   let fresh = try? await self.conversation(id: conversation.id),
                   let freshStamp = fresh.lastResponseAt,
                   abs(freshStamp.timeIntervalSince(stamp)) < 0.001 {
                    flagged.lastResponseAt = freshStamp
                    flagged.lastResponseMessageID = fresh.lastResponseMessageID
                }
            } else {
                // A stamp on a chat with no reply yet names no message.
                flagged.lastResponseAt = stamp
                flagged.lastResponseMessageID = nil
            }
        }
        try await cache.updateConversationReadState(
            .unread(lastResponseAt: flagged.lastResponseAt, lastResponseMessageID: flagged.lastResponseMessageID),
            profileID: profile.id,
            accountID: accountID,
            conversationID: conversation.id
        )
        return flagged
    }
}
