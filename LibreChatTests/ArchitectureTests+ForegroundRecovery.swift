import LibreChatDomain
import LibreChatProtocol
import XCTest
@testable import LibreChat

extension ArchitectureTests {
    func testVisibleChatAutomaticallyConsumesForegroundRecoveryOnce() async throws {
        let profileID = ServerProfileID(rawValue: "profile")
        let accountID = AccountID(rawValue: "account")
        let conversationID = ConversationID(rawValue: "conversation")
        let handle = GenerationHandle(
            profileID: profileID,
            accountID: accountID,
            clientRequestID: UUID(),
            streamID: "conversation",
            conversationID: conversationID,
            generationCreatedAt: 2_000,
            protocolVersion: 2
        )
        let response = ChatMessage(
            id: MessageID(rawValue: "assistant"),
            conversationID: conversationID,
            content: [.text("Recovered response")],
            author: .assistant(name: "Assistant")
        )
        let reconciled = GenerationSnapshot(handle: handle, state: .reconciling, response: response)
        let completed = GenerationSnapshot(handle: handle, state: .completed, response: response)
        let repository = ForegroundRecoveryRepositoryDouble(
            messagePages: [[], [response]],
            streams: [handle: [completed]]
        )
        let model = makeForegroundRecoveryChatModel(
            profileID: profileID,
            accountID: accountID,
            conversationID: conversationID,
            repository: repository
        )
        await model.loadIfNeeded()
        let signal = GenerationRecoverySignal(
            sequence: 1,
            profileID: profileID,
            accountID: accountID,
            activeSnapshots: [reconciled]
        )

        await model.applyForegroundGenerationRecovery(signal)
        await model.applyForegroundGenerationRecovery(signal)

        let resumedHandles = await repository.resumedGenerationHandles()
        let streamedHandles = await repository.streamedGenerationHandles()
        XCTAssertEqual(resumedHandles, [handle])
        XCTAssertEqual(streamedHandles, [handle])
        XCTAssertEqual(model.generationSnapshot?.state, .completed)
        XCTAssertEqual(model.messages, [response])
        XCTAssertFalse(model.isStreaming)
    }

    func testForegroundRecoveryRefreshesReconciledQueueAndHistoryWithoutActiveGeneration() async throws {
        let profileID = ServerProfileID(rawValue: "profile")
        let accountID = AccountID(rawValue: "account")
        let conversationID = ConversationID(rawValue: "conversation")
        let namespace = try FollowUpQueueNamespace(
            profileID: profileID,
            accountID: accountID,
            conversationID: conversationID
        )
        let sourceHandle = GenerationHandle(
            profileID: profileID,
            accountID: accountID,
            clientRequestID: UUID(),
            streamID: "conversation",
            conversationID: conversationID,
            generationCreatedAt: 1_000,
            protocolVersion: 2
        )
        let item = try FollowUpQueueItem(
            id: FollowUpQueueItemID(),
            namespace: namespace,
            order: FollowUpQueueOrder(rawValue: 1),
            text: "Saved follow-up",
            target: FollowUpTargetFingerprint(
                target: ConversationTarget(endpoint: "agents", agentID: "agent")
            ),
            sourceAnchor: FollowUpSourceAnchor(
                handle: sourceHandle,
                sourceUserMessageID: MessageID(rawValue: "source-user")
            )
        )
        let initialQueue = try FollowUpQueueSnapshot(namespace: namespace, items: [item])
        var updatedReducer = FollowUpQueueReducer(snapshot: initialQueue)
        try updatedReducer.block(itemID: item.id, reason: .requiresUserReview)
        let updatedQueue = updatedReducer.snapshot
        let source = ChatMessage(
            id: MessageID(rawValue: "source-user"),
            conversationID: conversationID,
            content: [.text("Source")],
            author: .user
        )
        let durable = ChatMessage(
            id: MessageID(rawValue: "durable-user"),
            conversationID: conversationID,
            parentMessageID: source.id,
            content: [.text("Saved follow-up")],
            author: .user
        )
        let repository = ForegroundRecoveryRepositoryDouble(
            messagePages: [[source], [source, durable]],
            followUpSnapshots: [initialQueue, updatedQueue]
        )
        let model = makeForegroundRecoveryChatModel(
            profileID: profileID,
            accountID: accountID,
            conversationID: conversationID,
            repository: repository
        )
        await model.loadIfNeeded()

        await model.applyForegroundGenerationRecovery(GenerationRecoverySignal(
            sequence: 1,
            profileID: profileID,
            accountID: accountID,
            activeSnapshots: []
        ))

        XCTAssertEqual(model.followUpQueue, updatedQueue)
        XCTAssertEqual(model.messages, [source, durable])
        let resumed = await repository.resumedGenerationHandles()
        XCTAssertTrue(resumed.isEmpty)
    }

    func testForegroundRecoveryFencesProfileAccountConversationAndExactActiveHandle() async {
        let profileID = ServerProfileID(rawValue: "profile")
        let accountID = AccountID(rawValue: "account")
        let conversationID = ConversationID(rawValue: "conversation")
        let activeHandle = GenerationHandle(
            profileID: profileID,
            accountID: accountID,
            clientRequestID: UUID(),
            streamID: "conversation",
            conversationID: conversationID,
            generationCreatedAt: 2_000,
            protocolVersion: 2
        )
        let replacementHandle = GenerationHandle(
            profileID: profileID,
            accountID: accountID,
            clientRequestID: UUID(),
            streamID: "conversation",
            conversationID: conversationID,
            generationCreatedAt: 3_000,
            protocolVersion: 2
        )
        let active = GenerationSnapshot(handle: activeHandle, state: .reconciling)
        let replacement = GenerationSnapshot(handle: replacementHandle, state: .reconciling)
        let terminal = GenerationSnapshot(handle: activeHandle, state: .completed)
        let repository = ForegroundRecoveryRepositoryDouble(
            streams: [activeHandle: []],
            reconciliations: [activeHandle: terminal]
        )
        let model = makeForegroundRecoveryChatModel(
            profileID: profileID,
            accountID: accountID,
            conversationID: conversationID,
            repository: repository
        )
        await model.loadIfNeeded()

        await model.applyForegroundGenerationRecovery(GenerationRecoverySignal(
            sequence: 1,
            profileID: ServerProfileID(rawValue: "other-profile"),
            accountID: accountID,
            activeSnapshots: [active]
        ))
        await model.applyForegroundGenerationRecovery(GenerationRecoverySignal(
            sequence: 2,
            profileID: profileID,
            accountID: accountID,
            activeSnapshots: [GenerationSnapshot(handle: GenerationHandle(
                profileID: profileID,
                accountID: AccountID(rawValue: "other-account"),
                clientRequestID: UUID(),
                streamID: "conversation",
                conversationID: conversationID,
                generationCreatedAt: 2_000,
                protocolVersion: 2
            ))]
        ))
        await model.applyForegroundGenerationRecovery(GenerationRecoverySignal(
            sequence: 3,
            profileID: profileID,
            accountID: accountID,
            activeSnapshots: [GenerationSnapshot(handle: GenerationHandle(
                profileID: profileID,
                accountID: accountID,
                clientRequestID: UUID(),
                streamID: "other-conversation",
                conversationID: ConversationID(rawValue: "other-conversation"),
                generationCreatedAt: 2_000,
                protocolVersion: 2
            ))]
        ))
        var resumedHandles = await repository.resumedGenerationHandles()
        XCTAssertTrue(resumedHandles.isEmpty)

        await model.applyForegroundGenerationRecovery(GenerationRecoverySignal(
            sequence: 4,
            profileID: profileID,
            accountID: accountID,
            activeSnapshots: [active]
        ))
        resumedHandles = await repository.resumedGenerationHandles()
        XCTAssertEqual(resumedHandles, [activeHandle])
        XCTAssertFalse(model.isStreaming)

        await model.applyForegroundGenerationRecovery(GenerationRecoverySignal(
            sequence: 5,
            profileID: profileID,
            accountID: accountID,
            activeSnapshots: [replacement]
        ))

        resumedHandles = await repository.resumedGenerationHandles()
        let reconciledHandles = await repository.reconciledGenerationHandles()
        XCTAssertEqual(resumedHandles, [activeHandle])
        XCTAssertEqual(reconciledHandles, [activeHandle])
        XCTAssertEqual(model.generationSnapshot?.state, .completed)
        XCTAssertFalse(model.isStreaming)
    }

    func testConnectivityRecoveryGateOnlyEmitsOfflineToOnlineEdges() {
        var gate = ConnectivityRecoveryGate()

        XCTAssertFalse(gate.receivesPath(reachable: true))
        XCTAssertFalse(gate.receivesPath(reachable: true))
        XCTAssertFalse(gate.receivesPath(reachable: false))
        XCTAssertFalse(gate.receivesPath(reachable: false))
        XCTAssertTrue(gate.receivesPath(reachable: true))
        XCTAssertFalse(gate.receivesPath(reachable: true))
        XCTAssertFalse(gate.receivesPath(reachable: false))
        XCTAssertTrue(gate.receivesPath(reachable: true))
    }

    func testConnectivityRecoveryRequiresExactOwnedHandleAndRetriesOncePerSignal() async {
        let profileID = ServerProfileID(rawValue: "profile")
        let accountID = AccountID(rawValue: "account")
        let conversationID = ConversationID(rawValue: "conversation")
        let handle = GenerationHandle(
            profileID: profileID,
            accountID: accountID,
            clientRequestID: UUID(),
            streamID: "conversation",
            conversationID: conversationID,
            generationCreatedAt: 2_000,
            protocolVersion: 2
        )
        let replacementHandle = GenerationHandle(
            profileID: profileID,
            accountID: accountID,
            clientRequestID: UUID(),
            streamID: "conversation",
            conversationID: conversationID,
            generationCreatedAt: 3_000,
            protocolVersion: 2
        )
        let recoverable = GenerationSnapshot(handle: handle, state: .reconciling)
        let repository = ForegroundRecoveryRepositoryDouble(streams: [handle: []])
        let model = makeForegroundRecoveryChatModel(
            profileID: profileID,
            accountID: accountID,
            conversationID: conversationID,
            repository: repository
        )
        await model.loadIfNeeded()

        // Foreground recovery establishes the visible model's exact handle.
        await model.applyForegroundGenerationRecovery(GenerationRecoverySignal(
            sequence: 1,
            profileID: profileID,
            accountID: accountID,
            activeSnapshots: [recoverable]
        ))

        await model.applyForegroundGenerationRecovery(GenerationRecoverySignal(
            sequence: 2,
            profileID: profileID,
            accountID: accountID,
            activeSnapshots: [GenerationSnapshot(handle: replacementHandle, state: .reconciling)],
            trigger: .connectivity
        ))
        await model.applyForegroundGenerationRecovery(GenerationRecoverySignal(
            sequence: 3,
            profileID: profileID,
            accountID: accountID,
            activeSnapshots: [GenerationSnapshot(handle: handle, state: .completed)],
            trigger: .connectivity
        ))
        await model.applyForegroundGenerationRecovery(GenerationRecoverySignal(
            sequence: 4,
            profileID: profileID,
            accountID: accountID,
            activeSnapshots: [recoverable],
            trigger: .connectivity
        ))
        await model.applyForegroundGenerationRecovery(GenerationRecoverySignal(
            sequence: 4,
            profileID: profileID,
            accountID: accountID,
            activeSnapshots: [recoverable],
            trigger: .connectivity
        ))
        await model.applyForegroundGenerationRecovery(GenerationRecoverySignal(
            sequence: 5,
            profileID: profileID,
            accountID: accountID,
            activeSnapshots: [recoverable],
            trigger: .connectivity
        ))

        let resumedHandles = await repository.resumedGenerationHandles()
        XCTAssertEqual(resumedHandles, [handle, handle, handle])
        XCTAssertFalse(model.isStreaming)
    }

    private func makeForegroundRecoveryChatModel(
        profileID: ServerProfileID,
        accountID: AccountID,
        conversationID: ConversationID,
        repository: any ChatFeatureRepository
    ) -> ChatModel {
        ChatModel(
            conversation: Conversation(id: conversationID, title: "Conversation"),
            profileID: profileID,
            accountID: accountID,
            repository: repository,
            uploadManager: nil,
            canGenerate: { true },
            compatibilityWarning: { nil },
            onUnauthorized: {},
            onConversationIdentityChanged: { _, _ in }
        )
    }
}
