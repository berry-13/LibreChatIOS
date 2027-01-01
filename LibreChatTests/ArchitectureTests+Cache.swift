import LibreChatDomain
import LibreChatProtocol
import XCTest
@testable import LibreChat

extension ArchitectureTests {
    func testLastPageCannotPruneAChatSavedDuringRefresh() async throws {
        RepositoryURLProtocolStub.handler = { request in
            let last = request.url?.query?.contains("cursor=") == true
            let body = last ? #"{"conversations":[]}"# : #"{"conversations":[],"nextCursor":"more"}"#
            return (Self.response(for: request, status: 200), Data(body.utf8))
        }
        let dependencies = try AppDependencies(inMemory: true)
        let (repository, _) = try await makeRepository(dependencies: dependencies)
        let first = try await repository.conversations(cursor: nil)
        let newChat = Conversation(id: .init(rawValue: "new"), title: "Just sent")
        try await dependencies.cache.save(
            page: .init(conversations: [newChat]), profileID: .init(rawValue: "profile"),
            accountID: .init(rawValue: "account"), completeSynchronization: false
        )
        _ = try await repository.conversations(cursor: first.nextCursor)
        let saved = try await repository.cachedConversations(limit: 25)
        XCTAssertEqual(saved?.conversations.map(\.id), [newChat.id])
    }

    func testProfileAndAccountCacheIsolationOnSameHost() async throws {
        let dependencies = try AppDependencies(inMemory: true)
        let first = ServerProfile(id: .init(rawValue: "one"), baseURL: URL(string: "https://chat.example.com")!, displayName: "One")
        let second = ServerProfile(id: .init(rawValue: "two"), baseURL: URL(string: "https://chat.example.com")!, displayName: "Two")
        let account = UserAccount(id: .init(rawValue: "account"))
        try await dependencies.cache.save(profile: first)
        try await dependencies.cache.save(profile: second)
        try await dependencies.cache.saveAccount(profileID: first.id, account: account)
        try await dependencies.cache.saveAccount(profileID: second.id, account: account)

        let firstConversation = Conversation(id: .init(rawValue: "first"), title: "First")
        try await dependencies.cache.save(
            page: ConversationPage(conversations: [firstConversation]),
            profileID: first.id,
            accountID: account.id,
            completeSynchronization: true
        )

        let firstCache = try await dependencies.cache.conversations(profileID: first.id, accountID: account.id, limit: 25)
        let secondCache = try await dependencies.cache.conversations(profileID: second.id, accountID: account.id, limit: 25)
        XCTAssertEqual(firstCache?.conversations, [firstConversation])
        XCTAssertNil(secondCache)
    }

    func testSignedOutCacheCannotRestoreAnOfflineIdentity() async throws {
        let dependencies = try AppDependencies(inMemory: true)
        let profileID = ServerProfileID(rawValue: "profile")
        let account = UserAccount(id: AccountID(rawValue: "account"), email: "person@example.com")
        try await dependencies.cache.saveAccount(profileID: profileID, account: account)

        try await dependencies.cache.setCacheVisible(
            false,
            profileID: profileID,
            accountID: account.id
        )

        let restored = try await dependencies.cache.lastVerifiedAccount(
            profileID: profileID,
            accountID: account.id
        )
        XCTAssertNil(restored)
    }

    func testOfflineIdentityIsBoundToTheSelectedProfileAccountPair() async throws {
        let dependencies = try AppDependencies(inMemory: true)
        let profileID = ServerProfileID(rawValue: "profile")
        let first = UserAccount(id: AccountID(rawValue: "first"), email: "first@example.com")
        let second = UserAccount(id: AccountID(rawValue: "second"), email: "second@example.com")
        try await dependencies.cache.saveAccount(profileID: profileID, account: first)
        try await dependencies.cache.saveAccount(profileID: profileID, account: second)

        let restored = try await dependencies.cache.lastVerifiedAccount(
            profileID: profileID,
            accountID: first.id
        )

        XCTAssertEqual(restored?.id, first.id)
    }

    func testPartialPagesDoNotDeleteAndCompleteBoundaryDoes() async throws {
        let dependencies = try AppDependencies(inMemory: true)
        let profile = ServerProfile(id: .init(rawValue: "profile"), baseURL: URL(string: "https://chat.example.com")!, displayName: "Test")
        let account = AccountID(rawValue: "account")
        let first = Conversation(id: .init(rawValue: "first"), title: "First")
        let second = Conversation(id: .init(rawValue: "second"), title: "Second")
        try await dependencies.cache.save(page: .init(conversations: [first, second]), profileID: profile.id, accountID: account, completeSynchronization: true)
        try await dependencies.cache.save(page: .init(conversations: [first], nextCursor: "more"), profileID: profile.id, accountID: account, completeSynchronization: false)
        let partial = try await dependencies.cache.conversations(profileID: profile.id, accountID: account, limit: 25)
        XCTAssertEqual(partial?.conversations.count, 2)
        try await dependencies.cache.save(page: .init(conversations: [first]), profileID: profile.id, accountID: account, completeSynchronization: true)
        let complete = try await dependencies.cache.conversations(profileID: profile.id, accountID: account, limit: 25)
        XCTAssertEqual(complete?.conversations, [first])
    }

    func testRepositoryCompletesConversationReconciliationAfterFinalPage() async throws {
        RepositoryURLProtocolStub.handler = { request in
            XCTAssertEqual(request.url?.path, "/api/convos")
            let cursor = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?
                .queryItems?.first(where: { $0.name == "cursor" })?.value
            if cursor == nil {
                return (
                    Self.response(for: request, status: 200),
                    Data(#"{"conversations":[{"conversationId":"first","title":"First"}],"nextCursor":"opaque-page-two"}"#.utf8)
                )
            }
            XCTAssertEqual(cursor, "opaque-page-two")
            return (
                Self.response(for: request, status: 200),
                Data(#"{"conversations":[{"conversationId":"second","title":"Second"}],"nextCursor":null}"#.utf8)
            )
        }
        let dependencies = try AppDependencies(inMemory: true)
        let profileID = ServerProfileID(rawValue: "profile")
        let accountID = AccountID(rawValue: "account")
        try await dependencies.cache.save(
            page: ConversationPage(conversations: [
                Conversation(id: ConversationID(rawValue: "stale"), title: "Stale")
            ]),
            profileID: profileID,
            accountID: accountID,
            completeSynchronization: true
        )
        let (repository, _) = try await makeRepository(dependencies: dependencies)

        let firstPage = try await repository.conversations(cursor: nil, limit: 1)
        _ = try await repository.conversations(cursor: firstPage.nextCursor, limit: 1)

        let cached = try await dependencies.cache.conversations(
            profileID: profileID,
            accountID: accountID,
            limit: 25
        )
        XCTAssertEqual(Set(cached?.conversations.map(\.id) ?? []), Set([
            ConversationID(rawValue: "first"),
            ConversationID(rawValue: "second")
        ]))
    }

    func testConversationDeletionPurgesDraftGenerationAndUploadRecovery() async throws {
        let dependencies = try AppDependencies(inMemory: true)
        let profileID = ServerProfileID(rawValue: "profile")
        let accountID = AccountID(rawValue: "account")
        let conversationID = ConversationID(rawValue: "conversation")
        try await dependencies.cache.save(
            page: ConversationPage(conversations: [
                Conversation(id: conversationID, title: "Delete me")
            ]),
            profileID: profileID,
            accountID: accountID,
            completeSynchronization: true
        )
        try await dependencies.cache.saveDraft(
            "Unsaved words",
            profileID: profileID,
            accountID: accountID,
            conversationID: conversationID
        )
        let handle = GenerationHandle(
            profileID: profileID,
            accountID: accountID,
            clientRequestID: UUID(),
            streamID: "conversation",
            conversationID: conversationID,
            generationCreatedAt: 1,
            protocolVersion: 2
        )
        try await dependencies.cache.save(GenerationSnapshot(handle: handle, state: .streaming))
        let localURL = FileManager.default.temporaryDirectory
            .appending(path: "librechat-delete-\(UUID().uuidString).txt")
        try Data("draft upload".utf8).write(to: localURL)
        try await dependencies.cache.save(upload: PendingUpload(
            profileID: profileID,
            accountID: accountID,
            conversationID: conversationID,
            localURL: localURL,
            filename: "draft.txt"
        ))

        try await dependencies.cache.deleteConversation(
            profileID: profileID,
            accountID: accountID,
            conversationID: conversationID
        )

        let draft = try await dependencies.cache.draft(
            profileID: profileID,
            accountID: accountID,
            conversationID: conversationID
        )
        let recoverable = try await dependencies.cache.recoverableGenerations(
            profileID: profileID,
            accountID: accountID
        )
        let uploads = try await dependencies.cache.uploads(
            profileID: profileID,
            accountID: accountID
        )
        XCTAssertEqual(draft, "")
        XCTAssertTrue(recoverable.isEmpty)
        XCTAssertTrue(uploads.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: localURL.path))
    }
}
