import LibreChatDomain
import LibreChatProtocol
import XCTest
@testable import LibreChat

extension ArchitectureTests {
    func testRepositorySharedLinkOwnerLifecycleUsesPinnedRoutes() async throws {
        let conversationID = ConversationID(rawValue: "conversation")
        let shareID = SharedLinkID(rawValue: "share-safe-id")
        RepositoryURLProtocolStub.handler = { request in
            switch (request.httpMethod, request.url?.path) {
            case ("GET", "/api/share/link/conversation"):
                return (
                    Self.response(for: request, status: 200),
                    Data(#"{"success":false,"shareId":null,"conversationId":"conversation"}"#.utf8)
                )
            case ("POST", "/api/share/conversation"):
                let body = try JSONSerialization.jsonObject(with: Self.bodyData(for: request)) as? [String: Any]
                XCTAssertEqual(body?["targetMessageId"] as? String, "message")
                XCTAssertNil(body?["snapshotFiles"])
                return (
                    Self.response(for: request, status: 200),
                    Data(#"{"_id":"resource","shareId":"share-safe-id","conversationId":"conversation","targetMessageId":"message"}"#.utf8)
                )
            case ("PATCH", "/api/share/share-safe-id"):
                return (
                    Self.response(for: request, status: 200),
                    Data(#"{"_id":"resource","shareId":"share-safe-id","conversationId":"conversation","targetMessageId":"message"}"#.utf8)
                )
            case ("DELETE", "/api/share/share-safe-id"):
                return (
                    Self.response(for: request, status: 200),
                    Data(#"{"_id":"resource","success":true,"shareId":"share-safe-id","message":"Shared link deleted"}"#.utf8)
                )
            default:
                XCTFail("Unexpected shared-link request: \(request.httpMethod ?? "nil") \(request.url?.path ?? "nil")")
                return (Self.response(for: request, status: 500), Data())
            }
        }
        let (repository, _) = try await makeRepository()
        let request = SharedLinkPublishRequest(targetMessageID: MessageID(rawValue: "message"))

        let initial = try await repository.sharedLink(for: conversationID)
        let created = try await repository.createSharedLink(for: conversationID, request: request)
        let updated = try await repository.updateSharedLink(shareID, request: request)
        let deleted = try await repository.deleteSharedLink(shareID)

        XCTAssertFalse(initial.isShared)
        XCTAssertEqual(created.shareID, shareID)
        XCTAssertEqual(updated.shareID, shareID)
        XCTAssertEqual(deleted.shareID, shareID)
    }

    func testRepositoryReadsPublicSnapshotWithoutBearerAndForksIntoCanonicalCache() async throws {
        RepositoryURLProtocolStub.handler = { request in
            switch (request.httpMethod, request.url?.path) {
            case ("GET", "/api/share/public-share"):
                XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
                let body = #"{"shareId":"public-share","conversationId":"pseudonymous-conversation","title":"Published","updatedAt":"2026-08-18T10:05:00Z","messages":[{"messageId":"pseudonymous-message","conversationId":"pseudonymous-conversation","sender":"Assistant","text":"Shared answer"}]}"#
                return (Self.response(for: request, status: 200), Data(body.utf8))
            case ("POST", "/api/share/public-share/fork"):
                XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer token")
                let object = try XCTUnwrap(
                    JSONSerialization.jsonObject(with: Self.bodyData(for: request)) as? [String: Any]
                )
                XCTAssertEqual(object["targetMessageIndex"] as? Int, 0)
                XCTAssertEqual(object["shareRevision"] as? String, "2026-08-18T10:05:00Z")
                let body = #"{"conversation":{"conversationId":"owned-conversation","title":"Forked"},"messages":[{"messageId":"owned-message","conversationId":"owned-conversation","sender":"Assistant","isCreatedByUser":false,"text":"Shared answer"}]}"#
                return (Self.response(for: request, status: 201), Data(body.utf8))
            default:
                XCTFail("Unexpected shared-snapshot request: \(request.httpMethod ?? "nil") \(request.url?.path ?? "nil")")
                return (Self.response(for: request, status: 500), Data())
            }
        }
        let dependencies = try AppDependencies(inMemory: true)
        let (repository, _) = try await makeRepository(dependencies: dependencies)
        let shareID = SharedLinkID(rawValue: "public-share")

        let snapshot = try await repository.sharedSnapshot(for: shareID)
        let forked = try await repository.forkSharedConversation(.init(
            shareID: shareID,
            targetMessageIndex: snapshot.messages.indices.last,
            shareRevision: snapshot.revision
        ))

        XCTAssertEqual(snapshot.conversationID, SharedConversationID(rawValue: "pseudonymous-conversation"))
        XCTAssertEqual(forked.conversation.id, ConversationID(rawValue: "owned-conversation"))
        let cachedConversations = try await dependencies.cache.conversations(
            profileID: ServerProfileID(rawValue: "profile"),
            accountID: AccountID(rawValue: "account"),
            limit: 10
        )
        XCTAssertEqual(cachedConversations?.conversations.map(\.id), [forked.conversation.id])
        let cachedMessages = try await dependencies.cache.messages(
            profileID: ServerProfileID(rawValue: "profile"),
            accountID: AccountID(rawValue: "account"),
            conversationID: forked.conversation.id
        )
        XCTAssertEqual(cachedMessages.map(\.id), [MessageID(rawValue: "owned-message")])
    }

    func testSharedSnapshotForkConflictRefreshesBeforeAllowingRetry() async {
        let repository = SharedSnapshotRepositoryDouble()
        let model = SharedSnapshotModel(
            shareID: SharedLinkID(rawValue: "share"),
            repository: repository,
            onUnauthorized: {}
        )

        await model.loadIfNeeded()
        let result = await model.fork()

        XCTAssertNil(result)
        XCTAssertEqual(model.state, .loaded)
        XCTAssertEqual(model.snapshot?.revision, SharedSnapshotRevision(rawValue: "revision-2"))
        XCTAssertTrue(model.operationError?.contains("changed") == true)
        let snapshotCalls = await repository.snapshotCallCount()
        XCTAssertEqual(snapshotCalls, 2)
    }

    func testSharedSnapshotRequiresRevisionBeforeForking() async {
        let repository = SharedSnapshotFailureRepository(mode: .missingRevision)
        let model = SharedSnapshotModel(
            shareID: SharedLinkID(rawValue: "share"),
            repository: repository,
            onUnauthorized: {}
        )

        await model.loadIfNeeded()
        let result = await model.fork()

        XCTAssertNil(result)
        XCTAssertFalse(model.canForkSnapshot)
        XCTAssertTrue(model.forkUnavailableReason?.contains("needs to copy it") == true)
        let missingRevisionForkCalls = await repository.forkCallCount()
        XCTAssertEqual(missingRevisionForkCalls, 0)
    }

    func testSharedSnapshotAmbiguousForkCannotBeRepeatedBlindly() async {
        let repository = SharedSnapshotFailureRepository(mode: .transport)
        let model = SharedSnapshotModel(
            shareID: SharedLinkID(rawValue: "share"),
            repository: repository,
            onUnauthorized: {}
        )

        await model.loadIfNeeded()
        let firstResult = await model.fork()
        let secondResult = await model.fork()
        XCTAssertNil(firstResult)
        XCTAssertNil(secondResult)

        XCTAssertTrue(model.forkOutcomeMayBeAmbiguous)
        XCTAssertFalse(model.canForkSnapshot)
        XCTAssertTrue(model.forkUnavailableReason?.contains("may already exist") == true)
        let ambiguousForkCalls = await repository.forkCallCount()
        XCTAssertEqual(ambiguousForkCalls, 1)
    }

    func testSharedSnapshotForkAuthorizationAndExpiryFailClosed() async {
        let forbiddenRepository = SharedSnapshotFailureRepository(mode: .forbidden)
        let forbiddenModel = SharedSnapshotModel(
            shareID: SharedLinkID(rawValue: "share"),
            repository: forbiddenRepository,
            onUnauthorized: {}
        )
        await forbiddenModel.loadIfNeeded()
        let forbiddenResult = await forbiddenModel.fork()
        XCTAssertNil(forbiddenResult)
        XCTAssertNotNil(forbiddenModel.snapshot)
        XCTAssertFalse(forbiddenModel.canForkSnapshot)
        XCTAssertTrue(forbiddenModel.forkUnavailableReason?.contains("not allowed") == true)

        let expiredRepository = SharedSnapshotFailureRepository(mode: .expired)
        let expiredModel = SharedSnapshotModel(
            shareID: SharedLinkID(rawValue: "share"),
            repository: expiredRepository,
            onUnauthorized: {}
        )
        await expiredModel.loadIfNeeded()
        let expiredResult = await expiredModel.fork()
        XCTAssertNil(expiredResult)
        XCTAssertNil(expiredModel.snapshot)
        XCTAssertEqual(expiredModel.state, .failed("This shared snapshot is no longer available."))
    }

    func testSharedSnapshotReloadDoesNotLetAnOlderResponseOverwriteNewerState() async {
        let repository = ControlledSharedSnapshotRepository()
        let model = SharedSnapshotModel(
            shareID: SharedLinkID(rawValue: "share"),
            repository: repository,
            onUnauthorized: {}
        )

        let firstLoad = Task { await model.reload() }
        await repository.waitForRequestCount(1)
        let secondLoad = Task { await model.reload() }
        await repository.waitForRequestCount(2)

        await repository.resolve(request: 2, title: "Newer", revision: "revision-2")
        await secondLoad.value
        await repository.resolve(request: 1, title: "Older", revision: "revision-1")
        await firstLoad.value

        XCTAssertEqual(model.snapshot?.title, "Newer")
        XCTAssertEqual(model.snapshot?.revision, SharedSnapshotRevision(rawValue: "revision-2"))
    }

    func testSharedLinkModelResolvesCreateConflictAndPreservesDeploymentSubpath() async {
        let repository = SharedLinkRepositoryDouble()
        let model = SharedLinkOwnerModel(
            conversationID: ConversationID(rawValue: "conversation"),
            baseURL: URL(string: "https://chat.example.com/librechat/")!,
            repository: repository,
            onUnauthorized: {}
        )

        let url = await model.create(targetMessageID: MessageID(rawValue: "message"))
        let lookupCount = await repository.lookupCount()
        let snapshotFiles = await repository.createdSnapshotFiles()

        XCTAssertEqual(url?.absoluteString, "https://chat.example.com/librechat/share/server-share")
        XCTAssertEqual(model.state, .available)
        XCTAssertEqual(lookupCount, 1)
        XCTAssertEqual(snapshotFiles, false, "The owner flow must opt out of file snapshots by default")
    }

    func testSharedLinkRefresh404ClearsKnownDeadURL() async {
        let repository = SharedLinkFailureRepositoryDouble(mode: .expiredOnUpdate)
        let model = SharedLinkOwnerModel(
            conversationID: ConversationID(rawValue: "conversation"),
            baseURL: URL(string: "https://chat.example.com")!,
            repository: repository,
            onUnauthorized: {}
        )
        await model.reload()
        XCTAssertEqual(model.state, .available)

        _ = await model.refresh(targetMessageID: nil, snapshotFiles: false)

        XCTAssertEqual(model.state, .absent)
        XCTAssertNil(model.link)
        XCTAssertNil(model.shareURL)
    }

    func testSharedLinkPermissionDenialIsExplicit() async {
        let repository = SharedLinkFailureRepositoryDouble(mode: .deniedOnCreate)
        let model = SharedLinkOwnerModel(
            conversationID: ConversationID(rawValue: "conversation"),
            baseURL: URL(string: "https://chat.example.com")!,
            repository: repository,
            onUnauthorized: {}
        )

        _ = await model.create(targetMessageID: nil, snapshotFiles: false)

        XCTAssertEqual(
            model.state,
            .failed("Your LibreChat role does not allow creating or updating shared links.")
        )
    }
}
