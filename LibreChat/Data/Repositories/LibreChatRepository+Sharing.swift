import Foundation
import LibreChatDomain
import LibreChatProtocol
import OSLog

extension LibreChatRepository {
    func sharedLink(for conversationID: ConversationID) async throws -> SharedLinkState {
        try await runtime.restClient.send(
            LibreChatSharedLinksAPI.lookup(conversationID: conversationID)
        ).domainModel(requestedConversationID: conversationID)
    }

    func createSharedLink(
        for conversationID: ConversationID,
        request: SharedLinkPublishRequest
    ) async throws -> SharedLinkMutationResult {
        let apiRequest = try LibreChatSharedLinksAPI.create(
            conversationID: conversationID,
            request: request
        )
        let result = try await runtime.restClient.send(apiRequest).domainModel()
        // The owner sheet presents this URL as the viewed conversation's;
        // a stale or foreign payload must never pass.
        guard result.conversationID == conversationID else {
            throw LibreChatProtocolError.invalidResponse
        }
        return result
    }

    func updateSharedLink(
        _ shareID: SharedLinkID,
        request: SharedLinkPublishRequest
    ) async throws -> SharedLinkMutationResult {
        let apiRequest = try LibreChatSharedLinksAPI.update(
            shareID: shareID,
            request: request
        )
        let result = try await runtime.restClient.send(apiRequest).domainModel()
        guard result.shareID == shareID else {
            throw LibreChatProtocolError.invalidResponse
        }
        return result
    }

    func deleteSharedLink(_ shareID: SharedLinkID) async throws -> SharedLinkDeletionResult {
        let result = try await runtime.restClient.send(
            try LibreChatSharedLinksAPI.delete(shareID: shareID)
        ).domainModel()
        // A malformed success payload naming another share must never clear
        // the requested link from the owner UI while it stays public.
        guard result.shareID == shareID else {
            throw LibreChatProtocolError.invalidResponse
        }
        return result
    }

    func sharedSnapshot(for shareID: SharedLinkID) async throws -> SharedConversationSnapshot {
        try await runtime.restClient.send(
            LibreChatSharedSnapshotsAPI.snapshot(shareID: shareID)
        ).domainModel(expectedShareID: shareID)
    }

    func forkSharedConversation(
        _ request: SharedConversationForkRequest
    ) async throws -> SharedConversationForkResult {
        let accountID = try activeAccountID()
        let apiRequest = try LibreChatSharedSnapshotsAPI.fork(request)
        let result = try await runtime.restClient.send(apiRequest).domainModel()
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
            // The server's validated response already proves creation. A local
            // cache failure must not turn that success into an ambiguous UI
            // that could tempt the user to create a duplicate fork.
            AppLog.persistence.error("Conversation fork cache persistence failed after authoritative creation.")
        }
        return result
    }
}
