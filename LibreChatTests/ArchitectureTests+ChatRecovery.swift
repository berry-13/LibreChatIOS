import LibreChatDomain
import LibreChatProtocol
import XCTest
@testable import LibreChat

extension ArchitectureTests {
    private var unfinishedHandle: GenerationHandle {
        GenerationHandle(
            profileID: .init(rawValue: "profile"), accountID: .init(rawValue: "account"),
            clientRequestID: UUID(), streamID: "conversation", conversationID: .init(rawValue: "conversation"),
            generationCreatedAt: 1000, protocolVersion: 2
        )
    }

    func testWaitingTextSurvivesCheckpointDuringQueueRequest() async throws {
        let handle = unfinishedHandle
        let repository = ChatFeatureRepositoryDouble(sendError: .invalidResponse)
        let model = makeInteractionChatModel(handle: handle, repository: repository)
        model.isDraftLoaded = true
        model.activeGeneration = handle
        model.isStreaming = true
        let text = "Save this before sending"
        model.draft = text
        model.draftChanged()
        let checked = AsyncStream<Void>.makeStream()
        await repository.whileEnqueueing {
            let atSend = await repository.savedDraft(conversationID: handle.conversationID)
            XCTAssertEqual(atSend, text)
            await model.checkpointDraft()
            let atClose = await repository.savedDraft(conversationID: handle.conversationID)
            XCTAssertEqual(atClose, text)
            checked.continuation.finish()
        }
        model.queueDraftOnServer(
            text: text, source: .init(handle: handle, userMessageID: .init(rawValue: "parent")), attachments: []
        )
        for await _ in checked.stream { }
    }

    func testTakenQueueMessageLeavesADraftWrittenSinceAlone() async {
        let handle = unfinishedHandle
        for newer in [String?.none, "Typed after opening the chat again"] {
            let repository = ChatFeatureRepositoryDouble(sendError: .invalidResponse)
            await repository.acceptQueuedTurns()
            let model = makeInteractionChatModel(handle: handle, repository: repository)
            model.isDraftLoaded = true
            model.activeGeneration = handle
            model.isStreaming = true
            model.draft = "Queue this"
            if let newer {
                await repository.whileEnqueueing {
                    await repository.saveDraft(newer, conversationID: handle.conversationID, accountID: handle.accountID)
                }
            }
            model.queueDraftOnServer(
                text: "Queue this", source: .init(handle: handle, userMessageID: .init(rawValue: "parent")), attachments: []
            )
            for _ in 0..<500 where model.followUpOperation != nil { await Task.yield() }
            model.suspendServerQueue()
            let saved = await repository.savedDraft(conversationID: handle.conversationID)
            XCTAssertEqual(saved, newer ?? "")
        }
    }

    func testForegroundRecoveryCannotTakeOverUnacknowledgedSend() async {
        let handle = unfinishedHandle
        let snapshot = GenerationSnapshot(handle: handle, state: .streaming)
        let repository = ChatFeatureRepositoryDouble(
            sendError: .unsupported("Refused"), recoverableSnapshots: [snapshot]
        )
        let model = makeInteractionChatModel(handle: handle, repository: repository)
        model.routingState = .authoritative
        model.historyState = .authoritative
        model.state = .loaded
        model.isDraftLoaded = true
        model.draft = "New question"
        await repository.whileSending {
            // The app reports this from its own task, not from the one sending.
            await Task {
                await model.applyForegroundGenerationRecovery(GenerationRecoverySignal(
                    sequence: 1, profileID: handle.profileID, accountID: handle.accountID,
                    activeSnapshots: [snapshot]
                ))
            }.value
        }
        model.send()
        let submission = model.sendTask
        await submission?.value
        XCTAssertEqual(model.draft, "New question")
        // The unfinished reply is still followed once the send is settled.
        for _ in 0..<500 where model.activeGeneration == nil { await Task.yield() }
        XCTAssertEqual(model.activeGeneration, handle)
    }

    func testChatModelRestoresDraftWhenGenerationOwnershipConflicts() async {
        let repository = ChatFeatureRepositoryDouble(
            sendError: LibreChatProtocolError.generationConflict(
                GenerationConflictDetails(
                    code: "GENERATION_PREDECESSOR_MISMATCH",
                    status: "predecessor_mismatch",
                    streamID: "conversation",
                    conversationID: "conversation",
                    generationCreatedAt: 2_000,
                    predecessorVerified: true,
                    active: true
                )
            )
        )
        let conversation = Conversation(
            id: ConversationID(localDraftID: UUID()),
            title: "New chat",
            target: ConversationTarget(endpoint: "agents", agentID: "agent")
        )
        let model = ChatModel(
            conversation: conversation,
            profileID: ServerProfileID(rawValue: "profile"),
            accountID: AccountID(rawValue: "account"),
            repository: repository,
            uploadManager: nil,
            canGenerate: { true },
            compatibilityWarning: { nil },
            onUnauthorized: {},
            onConversationIdentityChanged: { _, _ in }
        )
        await model.loadIfNeeded()
        model.draft = "Keep this message"

        model.send()

        for _ in 0..<100 {
            if !model.isStreaming { break }
            await Task.yield()
        }
        let sendCount = await repository.sendCount()
        XCTAssertEqual(sendCount, 1)
        XCTAssertFalse(model.isStreaming)
        XCTAssertEqual(model.draft, "Keep this message")
        XCTAssertTrue(model.messages.isEmpty)
        XCTAssertEqual(
            model.errorMessage,
            "Another reply is already running in this chat. Your message was not sent."
        )
    }

    func testUnfinishedReplyIsFollowedAfterANewMessageWasRefused() async {
        let handle = GenerationHandle(
            profileID: ServerProfileID(rawValue: "profile"),
            accountID: AccountID(rawValue: "account"),
            clientRequestID: UUID(),
            streamID: "conversation",
            conversationID: ConversationID(rawValue: "conversation"),
            generationCreatedAt: 1000,
            protocolVersion: 2
        )
        let model = makeInteractionChatModel(handle: handle, repository: ChatFeatureRepositoryDouble(
            sendError: .unsupported("Refused"),
            recoverableSnapshots: [GenerationSnapshot(handle: handle, state: .streaming)]
        ))
        model.routingState = .authoritative
        model.historyState = .authoritative
        model.state = .loaded
        model.isDraftLoaded = true
        model.draft = "Next question"

        model.send()
        XCTAssertTrue(model.isStreaming)
        await model.recoverGenerationIfNeeded()

        for _ in 0..<500 where model.activeGeneration == nil { await Task.yield() }
        XCTAssertEqual(model.activeGeneration, handle)
        XCTAssertEqual(model.draft, "Next question")
    }

    func testChatModelAdoptsProvenWinnerRestoresAndPersistsDraftWithoutResending() async {
        let profileID = ServerProfileID(rawValue: "profile")
        let accountID = AccountID(rawValue: "account")
        let conversationID = ConversationID(rawValue: "conversation")
        let winner = GenerationHandle(
            profileID: profileID,
            accountID: accountID,
            clientRequestID: UUID(),
            streamID: "conversation",
            conversationID: conversationID,
            generationCreatedAt: 2_000,
            protocolVersion: 2
        )
        let completed = GenerationSnapshot(handle: winner, state: .completed)
        let repository = ChatFeatureRepositoryDouble(
            sendOutcome: .handoff(winner),
            reconciliations: [winner: GenerationSnapshot(handle: winner, state: .streaming)],
            streamSnapshots: [winner: [completed]]
        )
        let model = ChatModel(
            conversation: Conversation(
                id: conversationID,
                title: "Test",
                target: ConversationTarget(endpoint: "agents", agentID: "agent")
            ),
            profileID: profileID,
            accountID: accountID,
            repository: repository,
            uploadManager: nil,
            canGenerate: { true },
            compatibilityWarning: { nil },
            onUnauthorized: {},
            onConversationIdentityChanged: { _, _ in }
        )
        await model.loadIfNeeded()
        model.draft = "Keep this unsent draft"
        model.send()

        for _ in 0..<1_000 {
            let resumed = await repository.resumedGenerationHandles()
            let streamed = await repository.streamedGenerationHandles()
            if resumed == [winner], streamed == [winner], !model.isStreaming { break }
            await Task.yield()
        }

        let sendCount = await repository.sendCount()
        let savedDraft = await repository.savedDraft(conversationID: conversationID)
        let resumedHandles = await repository.resumedGenerationHandles()
        let streamedHandles = await repository.streamedGenerationHandles()
        XCTAssertEqual(sendCount, 1)
        XCTAssertEqual(model.draft, "Keep this unsent draft")
        XCTAssertEqual(savedDraft, "Keep this unsent draft")
        XCTAssertEqual(resumedHandles, [winner])
        XCTAssertEqual(streamedHandles, [winner])
        XCTAssertFalse(model.messages.contains { $0.id.rawValue.hasPrefix("local-") })
        XCTAssertNil(model.errorMessage)
    }

    func testFailedReplyFreesTheMessageBoxWithItsReason() async {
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
        let failure = GenerationFailure(code: "failed", message: "The model did not answer.", isRecoverable: false)
        let repository = ChatFeatureRepositoryDouble(
            sendOutcome: .streaming(handle),
            streamSnapshots: [handle: [GenerationSnapshot(handle: handle, state: .failed(failure))]]
        )
        await repository.holdFollowUpDrain(true)
        let model = ChatModel(
            conversation: Conversation(
                id: conversationID,
                title: "Test",
                target: ConversationTarget(endpoint: "agents", agentID: "agent")
            ),
            profileID: profileID,
            accountID: accountID,
            repository: repository,
            uploadManager: nil,
            canGenerate: { true },
            compatibilityWarning: { nil },
            onUnauthorized: {},
            onConversationIdentityChanged: { _, _ in }
        )
        await model.loadIfNeeded()
        model.draft = "Hello"
        model.send()

        for _ in 0..<400 where model.errorMessage == nil {
            try? await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertEqual(model.errorMessage, "The model did not answer.")
        XCTAssertFalse(model.isStreaming, "Stop must not outlast the failure while the queue refreshes.")
        await repository.holdFollowUpDrain(false)
    }

    func testChatModelTerminalWinnerHandoffReloadsWithoutOpeningSSE() async {
        let profileID = ServerProfileID(rawValue: "profile")
        let accountID = AccountID(rawValue: "account")
        let conversationID = ConversationID(rawValue: "conversation")
        let winner = GenerationHandle(
            profileID: profileID,
            accountID: accountID,
            clientRequestID: UUID(),
            streamID: "conversation",
            conversationID: conversationID,
            generationCreatedAt: 2_000,
            protocolVersion: 2
        )
        let authoritative = ChatMessage(
            id: MessageID(rawValue: "server-assistant"),
            conversationID: conversationID,
            content: [.text("Already finished")],
            author: .assistant(name: "Assistant")
        )
        let repository = ChatFeatureRepositoryDouble(
            sendOutcome: .handoff(winner),
            serverMessages: [authoritative],
            reconciliations: [winner: GenerationSnapshot(handle: winner, state: .completed)]
        )
        let model = ChatModel(
            conversation: Conversation(
                id: conversationID,
                title: "Test",
                target: ConversationTarget(endpoint: "agents", agentID: "agent")
            ),
            profileID: profileID,
            accountID: accountID,
            repository: repository,
            uploadManager: nil,
            canGenerate: { true },
            compatibilityWarning: { nil },
            onUnauthorized: {},
            onConversationIdentityChanged: { _, _ in }
        )
        await model.loadIfNeeded()
        model.draft = "Keep this unsent draft"
        model.send()

        for _ in 0..<100 {
            if !model.isStreaming { break }
            await Task.yield()
        }

        XCTAssertEqual(model.messages, [authoritative])
        XCTAssertEqual(model.draft, "Keep this unsent draft")
        let resumedHandles = await repository.resumedGenerationHandles()
        let streamedHandles = await repository.streamedGenerationHandles()
        XCTAssertTrue(resumedHandles.isEmpty)
        XCTAssertTrue(streamedHandles.isEmpty)
    }

    func testChatModelKeepsProvenWinnerRecoverableAfterTransientHandoffReconcileFailure() async {
        let profileID = ServerProfileID(rawValue: "profile")
        let accountID = AccountID(rawValue: "account")
        let conversationID = ConversationID(rawValue: "conversation")
        let winner = GenerationHandle(
            profileID: profileID,
            accountID: accountID,
            clientRequestID: UUID(),
            streamID: "conversation",
            conversationID: conversationID,
            generationCreatedAt: 2_000,
            protocolVersion: 2
        )
        let repository = ChatFeatureRepositoryDouble(
            sendOutcome: .handoff(winner),
            reconciliationError: .transport("offline")
        )
        let model = ChatModel(
            conversation: Conversation(
                id: conversationID,
                title: "Test",
                target: ConversationTarget(endpoint: "agents", agentID: "agent")
            ),
            profileID: profileID,
            accountID: accountID,
            repository: repository,
            uploadManager: nil,
            canGenerate: { true },
            compatibilityWarning: { nil },
            onUnauthorized: {},
            onConversationIdentityChanged: { _, _ in }
        )
        await model.loadIfNeeded()
        model.draft = "Keep this unsent draft"
        model.send()

        for _ in 0..<100 {
            if !model.isStreaming { break }
            await Task.yield()
        }
        XCTAssertEqual(model.generationSnapshot?.handle, winner)
        XCTAssertEqual(model.generationSnapshot?.state, .reconciling)
        model.retryRecovery()
        for _ in 0..<100 {
            if !model.isStreaming { break }
            await Task.yield()
        }

        let sendCount = await repository.sendCount()
        XCTAssertEqual(sendCount, 1)
        let resumedHandles = await repository.resumedGenerationHandles()
        XCTAssertEqual(resumedHandles, [winner])
        XCTAssertEqual(model.draft, "Keep this unsent draft")
    }

    @MainActor
    func testChatModelSettledReceiptPromotesLocalConversationAndUsesAuthoritativeHistory() async {
        let profileID = ServerProfileID(rawValue: "profile")
        let accountID = AccountID(rawValue: "account")
        let localConversationID = ConversationID(localDraftID: UUID())
        let canonicalConversationID = ConversationID(rawValue: "canonical-conversation")
        let history = [
            ChatMessage(
                id: MessageID(rawValue: "server-user"),
                conversationID: canonicalConversationID,
                content: [.text("Claimed message")],
                author: .user
            ),
            ChatMessage(
                id: MessageID(rawValue: "server-assistant"),
                conversationID: canonicalConversationID,
                content: [.text("Authoritative reply")],
                author: .assistant(name: "Assistant")
            )
        ]
        let repository = ChatFeatureRepositoryDouble(
            sendOutcome: .settled(conversationID: canonicalConversationID),
            serverMessages: history
        )
        var identityChanges: [(previous: ConversationID, updated: ConversationID)] = []
        let model = ChatModel(
            conversation: Conversation(
                id: localConversationID,
                title: "New chat",
                target: ConversationTarget(endpoint: "agents", agentID: "agent")
            ),
            profileID: profileID,
            accountID: accountID,
            repository: repository,
            uploadManager: nil,
            canGenerate: { true },
            compatibilityWarning: { nil },
            onUnauthorized: {},
            onConversationIdentityChanged: { previous, updated in
                identityChanges.append((previous: previous, updated: updated.id))
            }
        )
        await model.loadIfNeeded()
        model.draft = "Claimed message"
        model.send()

        for _ in 0..<100 {
            if !model.isStreaming { break }
            await Task.yield()
        }

        XCTAssertFalse(model.isStreaming)
        XCTAssertEqual(model.draft, "")
        XCTAssertEqual(model.conversation.id, canonicalConversationID)
        XCTAssertEqual(identityChanges.first?.previous, localConversationID)
        XCTAssertEqual(identityChanges.first?.updated, canonicalConversationID)
        XCTAssertEqual(identityChanges.last?.previous, canonicalConversationID)
        XCTAssertEqual(identityChanges.last?.updated, canonicalConversationID)
        XCTAssertEqual(model.messages, history)
        XCTAssertFalse(model.messages.contains { $0.id.rawValue.hasPrefix("local-assistant-") })
    }

    @MainActor
    func testChatModelSettledReceiptNeverRestoresDraftWhenHistoryRefreshIsTransientlyUnavailable() async {
        let localConversationID = ConversationID(localDraftID: UUID())
        let canonicalConversationID = ConversationID(rawValue: "canonical-conversation")
        let repository = ChatFeatureRepositoryDouble(
            sendOutcome: .settled(conversationID: canonicalConversationID),
            messagesError: .transport("offline")
        )
        let model = ChatModel(
            conversation: Conversation(
                id: localConversationID,
                title: "New chat",
                target: ConversationTarget(endpoint: "agents", agentID: "agent")
            ),
            profileID: ServerProfileID(rawValue: "profile"),
            accountID: AccountID(rawValue: "account"),
            repository: repository,
            uploadManager: nil,
            canGenerate: { true },
            compatibilityWarning: { nil },
            onUnauthorized: {},
            onConversationIdentityChanged: { _, _ in }
        )
        await model.loadIfNeeded()
        model.draft = "Do not repost this"
        model.send()

        for _ in 0..<100 {
            if !model.isStreaming { break }
            await Task.yield()
        }

        XCTAssertFalse(model.isStreaming)
        XCTAssertEqual(model.draft, "")
        XCTAssertEqual(model.conversation.id, canonicalConversationID)
        let sendCount = await repository.sendCount()
        XCTAssertEqual(sendCount, 1)
        XCTAssertEqual(model.messages.count, 1)
        XCTAssertFalse(model.messages.contains { $0.id.rawValue.hasPrefix("local-assistant-") })
        XCTAssertTrue(
            model.errorMessage?.contains("This chat could not be loaded") == true
        )
    }

    func testChatModelInvalidResumeAcknowledgementDoesNotPermitASecondSubmissionWhenStatusIsUnavailable() async {
        let handle = GenerationHandle(
            profileID: ServerProfileID(rawValue: "profile"),
            accountID: AccountID(rawValue: "account"),
            clientRequestID: UUID(),
            streamID: "conversation",
            conversationID: ConversationID(rawValue: "conversation"),
            generationCreatedAt: 2_000,
            protocolVersion: 2
        )
        let interaction = PendingInteraction.userQuestion(
            UserQuestion(id: "question", prompt: "Continue?")
        )
        let pending = GenerationSnapshot(
            handle: handle,
            state: .awaitingApproval(interaction),
            pendingInteraction: interaction
        )
        let repository = ChatFeatureRepositoryDouble(
            recoverableSnapshots: [pending],
            interactionError: .invalidResponse,
            reconciliationError: .transport("status unavailable")
        )
        let model = makeInteractionChatModel(handle: handle, repository: repository)
        await model.loadIfNeeded()

        model.respondToInteraction(answer: "Yes")
        for _ in 0..<200 {
            if model.errorMessage?.contains("not clear whether your answer arrived") == true { break }
            await Task.yield()
        }
        model.respondToInteraction(answer: "Yes")
        for _ in 0..<20 { await Task.yield() }

        let responseCount = await repository.interactionResponseCount()
        XCTAssertEqual(responseCount, 1)
        XCTAssertTrue(model.isRespondingToInteraction)
        XCTAssertEqual(model.generationSnapshot?.handle, handle)
        XCTAssertEqual(model.generationSnapshot?.pendingInteraction, interaction)
    }
}
