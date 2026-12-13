import LibreChatDomain
import LibreChatProtocol
import SwiftData
import XCTest
@testable import LibreChat

extension ArchitectureTests {
    func testPersistentCacheFailureEntersExplicitDegradedState() {
        struct InjectedPersistentStoreFailure: Error {}

        let dependencies = AppDependencies.live { _, _ in
            throw InjectedPersistentStoreFailure()
        }
        let model = AppModel(dependencies: dependencies)

        XCTAssertEqual(
            dependencies.cacheHealth,
            .degraded(.persistentStoreUnavailable)
        )
        XCTAssertNotNil(dependencies.cacheHealth.repairNotice)
        XCTAssertEqual(model.cacheHealth, dependencies.cacheHealth)
        XCTAssertNotNil(model.cacheRepairNotice)
        XCTAssertFalse(model.cacheRepairNotice?.contains("/") == true)
        XCTAssertFalse(dependencies.cacheHealth.allowsUserInitiatedClear)
    }

    func testPersistentCacheFailureIsRepairedByDiscardingTheStoreOnce() throws {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: "LibreChatCacheRepair-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let storeURL = directory.appending(path: "cache.store")
        // A stale write-ahead sidecar must not survive the repair.
        XCTAssertTrue(
            FileManager.default.createFile(atPath: storeURL.path + "-wal", contents: Data([0x1])),
            "The repair test needs a pre-existing sidecar to prove discarding"
        )

        var attempts = 0
        let dependencies = AppDependencies.live(
            persistentContainerFactory: { schema, _ in
                attempts += 1
                if attempts == 1 {
                    // A corrupt-file signature is the only failure class
                    // allowed to discard the persistent store.
                    throw NSError(domain: NSCocoaErrorDomain, code: 258)
                }
                return try ModelContainer(
                    for: schema,
                    configurations: [ModelConfiguration(isStoredInMemoryOnly: true)]
                )
            },
            storeURL: storeURL
        )

        XCTAssertEqual(
            attempts,
            2,
            "The store must be discarded and rebuilt exactly once before degrading"
        )
        XCTAssertEqual(dependencies.cacheHealth, .healthyPersistent)
        XCTAssertNil(AppModel(dependencies: dependencies).cacheRepairNotice)
        XCTAssertFalse(FileManager.default.fileExists(atPath: storeURL.path + "-wal"))
    }

    /// Transient failures (disk pressure, temporary I/O) must leave the store
    /// on disk, it holds unsent drafts and staged uploads, and degrade to
    /// the in-memory recovery store instead of destroying user data.
    func testTransientPersistentCacheFailureKeepsTheStoreOnDisk() throws {
        struct InjectedTransientFailure: Error {}
        let directory = FileManager.default.temporaryDirectory
            .appending(path: "LibreChatCacheTransient-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let storeURL = directory.appending(path: "cache.store")
        XCTAssertTrue(
            FileManager.default.createFile(atPath: storeURL.path + "-wal", contents: Data([0x1])),
            "The transient test needs a pre-existing sidecar to prove it survives"
        )

        let dependencies = AppDependencies.live(
            persistentContainerFactory: { _, _ in throw InjectedTransientFailure() },
            storeURL: storeURL
        )

        XCTAssertEqual(dependencies.cacheHealth, .degraded(.persistentStoreUnavailable))
        XCTAssertTrue(
            FileManager.default.fileExists(atPath: storeURL.path + "-wal"),
            "Transient failures must not delete the store"
        )
        XCTAssertNotNil(AppModel(dependencies: dependencies).cacheRepairNotice)
    }

    func testV1PersistentCacheRoundTripsAcrossContainerReopen() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: "LibreChatCacheRoundTrip-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let storeURL = directory.appending(path: "cache.store")
        let profileID = ServerProfileID(rawValue: "round-trip-profile")
        let accountID = AccountID(rawValue: "round-trip-account")
        let conversationID = ConversationID(rawValue: "round-trip-conversation")
        let profile = ServerProfile(
            id: profileID,
            baseURL: try XCTUnwrap(URL(string: "https://cache.example.com")),
            displayName: "Cache test",
            accountIdentifier: accountID,
            capabilities: ServerCapabilities(generation: .resumable(version: 2))
        )
        let account = UserAccount(
            id: accountID,
            name: "Cache User",
            email: "cache@example.com"
        )
        let fetchedAt = Date(timeIntervalSince1970: 1_725_000_000)
        let conversation = Conversation(
            id: conversationID,
            title: "Persistent conversation",
            model: "test-model",
            updatedAt: fetchedAt
        )
        let message = ChatMessage(
            id: MessageID(rawValue: "round-trip-message"),
            conversationID: conversationID,
            content: [.text("Persisted response")],
            author: .assistant(name: "Assistant"),
            createdAt: fetchedAt
        )
        let handle = GenerationHandle(
            profileID: profileID,
            accountID: accountID,
            clientRequestID: UUID(),
            streamID: "round-trip-stream",
            conversationID: conversationID,
            generationCreatedAt: 1_725_000_001_000,
            protocolVersion: 2
        )
        let snapshot = GenerationSnapshot(
            handle: handle,
            state: .reconciling,
            response: message,
            updatedAt: fetchedAt
        )
        let upload = PendingUpload(
            id: UUID(),
            profileID: profileID,
            accountID: accountID,
            conversationID: conversationID,
            localURL: directory.appending(path: "staged.txt"),
            filename: "staged.txt",
            mimeType: "text/plain",
            progress: 0.25,
            state: .uploading
        )

        var writer: AppDependencies? = try AppDependencies(storeURL: storeURL)
        XCTAssertEqual(writer?.cacheHealth, .healthyPersistent)
        try await writer?.cache.save(profile: profile, selected: true)
        try await writer?.cache.saveAccount(profileID: profileID, account: account)
        try await writer?.cache.save(
            page: ConversationPage(
                conversations: [conversation],
                fetchedAt: fetchedAt,
                isFromCache: false
            ),
            profileID: profileID,
            accountID: accountID,
            completeSynchronization: true
        )
        try await writer?.cache.save(
            messages: [message],
            profileID: profileID,
            accountID: accountID,
            conversationID: conversationID
        )
        try await writer?.cache.saveDraft(
            "Persistent draft",
            profileID: profileID,
            accountID: accountID,
            conversationID: conversationID
        )
        try await writer?.cache.save(snapshot)
        try await writer?.cache.save(upload: upload)
        writer = nil

        let reader = try AppDependencies(storeURL: storeURL)
        let reopenedProfiles = try await reader.cache.profiles()
        let reopenedAccount = try await reader.cache.lastVerifiedAccount(
            profileID: profileID,
            accountID: accountID
        )
        let reopenedPage = try await reader.cache.conversations(
            profileID: profileID,
            accountID: accountID,
            limit: 20
        )
        let reopenedMessages = try await reader.cache.messages(
            profileID: profileID,
            accountID: accountID,
            conversationID: conversationID
        )
        let reopenedDraft = try await reader.cache.draft(
            profileID: profileID,
            accountID: accountID,
            conversationID: conversationID
        )
        let reopenedGenerations = try await reader.cache.recoverableGenerations(
            profileID: profileID,
            accountID: accountID
        )
        let reopenedUploads = try await reader.cache.uploads(
            profileID: profileID,
            accountID: accountID
        )

        XCTAssertEqual(reopenedProfiles, [profile])
        XCTAssertEqual(reopenedAccount, account)
        XCTAssertEqual(reopenedPage?.conversations, [conversation])
        XCTAssertEqual(reopenedMessages, [message])
        XCTAssertEqual(reopenedDraft, "Persistent draft")
        XCTAssertEqual(reopenedGenerations, [snapshot])
        XCTAssertEqual(reopenedUploads, [upload])
    }

    func testTerminalSteerAcknowledgementSurvivesReopenAndNilEpochKeyCollisions() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: "LibreChatSteerRecovery-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let storeURL = directory.appending(path: "cache.store")
        let profileID = ServerProfileID(rawValue: "profile")
        let accountID = AccountID(rawValue: "account")
        let conversationID = ConversationID(rawValue: "conversation")
        let handleA = GenerationHandle(
            profileID: profileID,
            accountID: accountID,
            clientRequestID: UUID(),
            streamID: "conversation",
            conversationID: conversationID,
            generationCreatedAt: nil,
            protocolVersion: 2
        )
        let handleB = GenerationHandle(
            profileID: profileID,
            accountID: accountID,
            clientRequestID: UUID(),
            streamID: "conversation",
            conversationID: conversationID,
            generationCreatedAt: nil,
            protocolVersion: 2
        )
        let first = PendingSteer(id: "server-a1", clientSteerID: "client-a1", text: "First")
        let second = PendingSteer(id: "server-a2", clientSteerID: "client-a2", text: "Second")
        let sibling = PendingSteer(id: "server-b", clientSteerID: "client-b", text: "Sibling")

        var writer: AppDependencies? = try AppDependencies(storeURL: storeURL)
        try await writer?.cache.save(GenerationSnapshot(
            handle: handleA,
            state: .completed,
            recoverableSteers: [first, second]
        ))
        try await writer?.cache.save(GenerationSnapshot(
            handle: handleB,
            state: .aborted,
            recoverableSteers: [sibling]
        ))
        writer = nil

        var reader: AppDependencies? = try AppDependencies(storeURL: storeURL)
        let reopened = try await reader?.cache.terminalSteerRecoveries(
            profileID: profileID,
            accountID: accountID,
            conversationID: conversationID
        )
        XCTAssertEqual(Set(reopened?.map(\.handle) ?? []), Set([handleA, handleB]))
        let reopenedActive = try await reader?.cache.recoverableGenerations(
            profileID: profileID,
            accountID: accountID
        )
        XCTAssertTrue(reopenedActive?.isEmpty == true)

        let incompleteIdentity = try await reader?.cache.acknowledgeTerminalSteers(
            profileID: profileID,
            accountID: accountID,
            conversationID: conversationID,
            handle: handleA,
            identities: [.init(id: first.id)]
        )
        XCTAssertEqual(incompleteIdentity?.steers, [first, second])
        let partial = try await reader?.cache.acknowledgeTerminalSteers(
            profileID: profileID,
            accountID: accountID,
            conversationID: conversationID,
            handle: handleA,
            identities: [first.recoveryIdentity]
        )
        XCTAssertEqual(partial?.steers, [second])
        let duplicate = try await reader?.cache.acknowledgeTerminalSteers(
            profileID: profileID,
            accountID: accountID,
            conversationID: conversationID,
            handle: handleA,
            identities: [first.recoveryIdentity]
        )
        XCTAssertEqual(duplicate?.steers, [second])
        reader = nil

        let secondReader = try AppDependencies(storeURL: storeURL)
        let afterSecondReopen = try await secondReader.cache.terminalSteerRecoveries(
            profileID: profileID,
            accountID: accountID,
            conversationID: conversationID
        )
        XCTAssertEqual(
            Dictionary(uniqueKeysWithValues: afterSecondReopen.map { ($0.handle, $0.steers.map(\.id)) }),
            [handleA: ["server-a2"], handleB: ["server-b"]]
        )

        let fullyAcknowledged = try await secondReader.cache.acknowledgeTerminalSteers(
            profileID: profileID,
            accountID: accountID,
            conversationID: conversationID,
            handle: handleA,
            identities: [second.recoveryIdentity]
        )
        XCTAssertNil(fullyAcknowledged)
        let remaining = try await secondReader.cache.terminalSteerRecoveries(
            profileID: profileID,
            accountID: accountID,
            conversationID: conversationID
        )
        XCTAssertEqual(remaining.map(\.handle), [handleB])
    }

    func testTerminalSteerRecoveryAcknowledgementIsNamespaceAndHandleIsolated() async throws {
        let dependencies = try AppDependencies(inMemory: true)
        let conversationID = ConversationID(rawValue: "conversation")
        let contexts: [(ServerProfileID, AccountID, String)] = [
            (.init(rawValue: "profile"), .init(rawValue: "account"), "target"),
            (.init(rawValue: "profile"), .init(rawValue: "account-sibling"), "sibling-account"),
            (.init(rawValue: "profile-sibling"), .init(rawValue: "account"), "sibling-profile")
        ]
        var handles: [GenerationHandle] = []
        for (profileID, accountID, steerID) in contexts {
            let handle = GenerationHandle(
                profileID: profileID,
                accountID: accountID,
                clientRequestID: UUID(),
                streamID: "conversation",
                conversationID: conversationID,
                generationCreatedAt: 10,
                protocolVersion: 2
            )
            handles.append(handle)
            try await dependencies.cache.save(GenerationSnapshot(
                handle: handle,
                state: .completed,
                recoverableSteers: [PendingSteer(id: steerID, text: steerID)]
            ))
        }

        do {
            _ = try await dependencies.cache.acknowledgeTerminalSteers(
                profileID: handles[0].profileID,
                accountID: handles[0].accountID,
                conversationID: .init(rawValue: "another-conversation"),
                handle: handles[0],
                identities: [.init(id: "target")]
            )
            XCTFail("A mismatched conversation must fail closed")
        } catch let error as RecoverableSteerError {
            XCTAssertEqual(error, .contextMismatch)
        }

        _ = try await dependencies.cache.acknowledgeTerminalSteers(
            profileID: handles[0].profileID,
            accountID: handles[0].accountID,
            conversationID: conversationID,
            handle: handles[0],
            identities: [.init(id: "target")]
        )
        for handle in handles.dropFirst() {
            let batches = try await dependencies.cache.terminalSteerRecoveries(
                profileID: handle.profileID,
                accountID: handle.accountID,
                conversationID: conversationID
            )
            XCTAssertEqual(batches.map(\.handle), [handle])
        }
    }

    func testLegacyNilEpochGenerationRecordKeyRemainsExactlyReadableAndRemovable() async throws {
        let dependencies = try AppDependencies(inMemory: true)
        let handle = GenerationHandle(
            profileID: .init(rawValue: "legacy-profile"),
            accountID: .init(rawValue: "legacy-account"),
            clientRequestID: UUID(),
            streamID: "legacy-stream",
            conversationID: .init(rawValue: "legacy-conversation"),
            generationCreatedAt: nil,
            protocolVersion: 2
        )
        let snapshot = GenerationSnapshot(
            handle: handle,
            state: .completed,
            recoverableSteers: [PendingSteer(id: "legacy-steer", text: "Still owned")]
        )
        let namespace = CacheNamespace.key(profileID: handle.profileID, accountID: handle.accountID)
        let container = await dependencies.cache.container
        let context = ModelContext(container)
        let record = GenerationRecoveryRecord(namespace: namespace, snapshot: snapshot)
        record.recordKey = "\(namespace)|generation|\(handle.streamID)|0"
        context.insert(record)
        try context.save()

        let batches = try await dependencies.cache.terminalSteerRecoveries(
            profileID: handle.profileID,
            accountID: handle.accountID,
            conversationID: handle.conversationID
        )
        XCTAssertEqual(batches.first?.handle, handle)
        XCTAssertEqual(batches.first?.steers.map(\.id), ["legacy-steer"])

        try await dependencies.cache.remove(handle: handle)
        let removed = try await dependencies.cache.terminalSteerRecoveries(
            profileID: handle.profileID,
            accountID: handle.accountID,
            conversationID: handle.conversationID
        )
        XCTAssertTrue(removed.isEmpty)
    }

    func testCachePurgesUseExactStoredProfileAndAccountOwnership() async throws {
        let dependencies = try AppDependencies(inMemory: true)
        let baseURL = try XCTUnwrap(URL(string: "https://cache.example.com"))
        let targetProfileID = ServerProfileID(rawValue: "profile")
        let collidingProfileID = ServerProfileID(rawValue: "profile|shadow")
        let targetAccountID = AccountID(rawValue: "account")
        let siblingAccountID = AccountID(rawValue: "account-extra")
        let conversationIDs = [
            ConversationID(rawValue: "target"),
            ConversationID(rawValue: "sibling"),
            ConversationID(rawValue: "other-profile")
        ]

        let targetProfile = ServerProfile(
            id: targetProfileID,
            baseURL: baseURL,
            displayName: "Target",
            accountIdentifier: targetAccountID
        )
        let collidingProfile = ServerProfile(
            id: collidingProfileID,
            baseURL: baseURL,
            displayName: "Other",
            accountIdentifier: targetAccountID
        )
        try await dependencies.cache.save(profile: targetProfile)
        try await dependencies.cache.save(profile: collidingProfile)

        for (profileID, accountID, conversationID) in [
            (targetProfileID, targetAccountID, conversationIDs[0]),
            (targetProfileID, siblingAccountID, conversationIDs[1]),
            (collidingProfileID, targetAccountID, conversationIDs[2])
        ] {
            try await dependencies.cache.saveAccount(
                profileID: profileID,
                account: UserAccount(id: accountID, name: conversationID.rawValue)
            )
            try await dependencies.cache.save(
                page: ConversationPage(
                    conversations: [Conversation(id: conversationID, title: conversationID.rawValue)],
                    fetchedAt: Date(),
                    isFromCache: false
                ),
                profileID: profileID,
                accountID: accountID,
                completeSynchronization: true
            )
        }

        try await dependencies.cache.purge(
            profileID: targetProfileID,
            accountID: targetAccountID
        )
        let removedAccount = try await dependencies.cache.lastVerifiedAccount(
            profileID: targetProfileID,
            accountID: targetAccountID
        )
        let siblingAfterAccountPurge = try await dependencies.cache.conversations(
            profileID: targetProfileID,
            accountID: siblingAccountID,
            limit: 10
        )
        XCTAssertNil(removedAccount)
        XCTAssertEqual(siblingAfterAccountPurge?.conversations.map(\.id), [conversationIDs[1]])

        try await dependencies.cache.purge(profileID: targetProfileID)
        let targetSiblingAfterProfilePurge = try await dependencies.cache.lastVerifiedAccount(
            profileID: targetProfileID,
            accountID: siblingAccountID
        )
        let collidingProfileAccount = try await dependencies.cache.lastVerifiedAccount(
            profileID: collidingProfileID,
            accountID: targetAccountID
        )
        let collidingProfileConversations = try await dependencies.cache.conversations(
            profileID: collidingProfileID,
            accountID: targetAccountID,
            limit: 10
        )
        XCTAssertNil(targetSiblingAfterProfilePurge)
        XCTAssertNotNil(collidingProfileAccount)
        XCTAssertEqual(collidingProfileConversations?.conversations.map(\.id), [conversationIDs[2]])
    }
}
