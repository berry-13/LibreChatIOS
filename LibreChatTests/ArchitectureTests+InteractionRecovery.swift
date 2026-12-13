import LibreChatDomain
import LibreChatProtocol
import XCTest
@testable import LibreChat

extension ArchitectureTests {
    func testChatModelInteractionSubmissionUsesTheCompleteOwnedHandleWhenActionIDsCollide() async {
        let profileID = ServerProfileID(rawValue: "profile")
        let accountID = AccountID(rawValue: "account")
        let conversationID = ConversationID(rawValue: "conversation")
        let owned = GenerationHandle(
            profileID: profileID,
            accountID: accountID,
            clientRequestID: UUID(),
            streamID: "conversation",
            conversationID: conversationID,
            generationCreatedAt: 2_000,
            protocolVersion: 2
        )
        let foreign = GenerationHandle(
            profileID: profileID,
            accountID: AccountID(rawValue: "other-account"),
            clientRequestID: UUID(),
            streamID: "conversation",
            conversationID: conversationID,
            generationCreatedAt: 3_000,
            protocolVersion: 2
        )
        let interaction = PendingInteraction.userQuestion(
            UserQuestion(id: "same-action", prompt: "Continue?")
        )
        let ownedPending = GenerationSnapshot(
            handle: owned,
            state: .awaitingApproval(interaction),
            pendingInteraction: interaction
        )
        let foreignPending = GenerationSnapshot(
            handle: foreign,
            state: .awaitingApproval(interaction),
            pendingInteraction: interaction
        )
        let repository = ChatFeatureRepositoryDouble(
            recoverableSnapshots: [foreignPending, ownedPending],
            reconciliations: [owned: ownedPending]
        )
        let model = makeInteractionChatModel(handle: owned, repository: repository)
        await model.loadIfNeeded()
        for _ in 0..<100 {
            if !model.isStreaming { break }
            await Task.yield()
        }

        model.respondToInteraction(answer: "Yes")
        for _ in 0..<100 {
            if await repository.interactionResponseCount() == 1 { break }
            await Task.yield()
        }

        let submittedHandles = await repository.interactionResponseHandles()
        XCTAssertEqual(submittedHandles, [owned])
        XCTAssertFalse(submittedHandles.contains(foreign))
    }

    func testChatModelUnauthorizedInteractionResponseInvokesSessionExpiryPolicy() async {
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
            interactionError: .unauthorized,
            reconciliations: [handle: pending]
        )
        var unauthorizedCount = 0
        let model = makeInteractionChatModel(
            handle: handle,
            repository: repository,
            onUnauthorized: { unauthorizedCount += 1 }
        )
        await model.loadIfNeeded()
        for _ in 0..<100 {
            if !model.isStreaming { break }
            await Task.yield()
        }

        model.respondToInteraction(answer: "Yes")
        for _ in 0..<100 {
            if unauthorizedCount == 1 { break }
            await Task.yield()
        }

        let responseCount = await repository.interactionResponseCount()
        XCTAssertEqual(responseCount, 1)
        XCTAssertEqual(unauthorizedCount, 1)
        XCTAssertFalse(model.isRespondingToInteraction)
    }

    func testChatModelAcknowledgedInteractionAttachFailureStaysRecoverableWithoutReposting() async {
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
            reconciliations: [handle: pending],
            resumeFailure: .transport("stream unavailable"),
            resumeFailureCall: 2
        )
        let model = makeInteractionChatModel(handle: handle, repository: repository)
        await model.loadIfNeeded()
        for _ in 0..<100 {
            if !model.isStreaming { break }
            await Task.yield()
        }

        model.respondToInteraction(answer: "Yes")
        for _ in 0..<200 {
            if model.errorMessage?.contains("response was submitted") == true { break }
            await Task.yield()
        }

        let responsesAfterFailure = await repository.interactionResponseCount()
        let resumesAfterFailure = await repository.resumedGenerationHandles()
        XCTAssertEqual(responsesAfterFailure, 1)
        XCTAssertEqual(resumesAfterFailure, [handle, handle])
        XCTAssertNil(model.generationSnapshot?.pendingInteraction)
        XCTAssertFalse(model.isRespondingToInteraction)
        XCTAssertFalse(model.isStreaming)

        model.respondToInteraction(answer: "Yes")
        model.retryRecovery()
        for _ in 0..<100 {
            if await repository.resumedGenerationHandles().count == 3 { break }
            await Task.yield()
        }

        let responsesAfterRecovery = await repository.interactionResponseCount()
        XCTAssertEqual(responsesAfterRecovery, 1, "Recovery must reopen the stream without repeating the consumed response")
    }

    func testChatModelAcknowledgedInteractionAttachCancellationStaysRecoverableWithoutReposting() async {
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
            reconciliations: [handle: pending],
            resumeCancellationCall: 2
        )
        let model = makeInteractionChatModel(handle: handle, repository: repository)
        await model.loadIfNeeded()
        for _ in 0..<100 {
            if !model.isStreaming { break }
            await Task.yield()
        }

        model.respondToInteraction(answer: "Yes")
        for _ in 0..<200 {
            if model.errorMessage?.contains("response was submitted") == true { break }
            await Task.yield()
        }

        let responseCount = await repository.interactionResponseCount()
        XCTAssertEqual(responseCount, 1)
        XCTAssertNil(model.generationSnapshot?.pendingInteraction)
        XCTAssertFalse(model.isRespondingToInteraction)
        XCTAssertFalse(model.isStreaming)

        model.respondToInteraction(answer: "Yes")
        model.retryRecovery()
        for _ in 0..<100 {
            if await repository.resumedGenerationHandles().count == 3 { break }
            await Task.yield()
        }
        let responseCountAfterRecovery = await repository.interactionResponseCount()
        XCTAssertEqual(responseCountAfterRecovery, 1)
    }

    func testChatModelAcknowledgedInteractionStreamCancellationStaysRecoverableWithoutReposting() async {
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
            reconciliations: [handle: pending],
            streamCancellationCall: 2
        )
        let model = makeInteractionChatModel(handle: handle, repository: repository)
        await model.loadIfNeeded()
        for _ in 0..<100 {
            if !model.isStreaming { break }
            await Task.yield()
        }

        model.respondToInteraction(answer: "Yes")
        for _ in 0..<200 {
            if model.errorMessage?.contains("response was submitted") == true { break }
            await Task.yield()
        }

        let responseCountAfterSubmission = await repository.interactionResponseCount()
        XCTAssertEqual(responseCountAfterSubmission, 1)
        XCTAssertNil(model.generationSnapshot?.pendingInteraction)
        XCTAssertFalse(model.isRespondingToInteraction)
        XCTAssertFalse(model.isStreaming)

        model.respondToInteraction(answer: "Yes")
        model.retryRecovery()
        for _ in 0..<100 {
            if await repository.resumedGenerationHandles().count == 3 { break }
            await Task.yield()
        }
        let responseCountAfterRetry = await repository.interactionResponseCount()
        XCTAssertEqual(responseCountAfterRetry, 1)
    }

    func testChatModelAcknowledgedInteractionResume401ClearsPendingWithoutReposting() async {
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
            reconciliations: [handle: pending],
            resumeFailure: .unauthorized,
            resumeFailureCall: 2
        )
        var unauthorizedCount = 0
        let model = makeInteractionChatModel(
            handle: handle,
            repository: repository,
            onUnauthorized: { unauthorizedCount += 1 }
        )
        await model.loadIfNeeded()
        for _ in 0..<100 {
            if !model.isStreaming { break }
            await Task.yield()
        }

        model.respondToInteraction(answer: "Yes")
        for _ in 0..<200 {
            if unauthorizedCount == 1 { break }
            await Task.yield()
        }

        let responseCount = await repository.interactionResponseCount()
        let resumedHandles = await repository.resumedGenerationHandles()
        XCTAssertEqual(responseCount, 1)
        XCTAssertEqual(resumedHandles, [handle, handle])
        XCTAssertNil(model.generationSnapshot?.pendingInteraction)
        XCTAssertFalse(model.isRespondingToInteraction)
        XCTAssertFalse(model.isStreaming)
        XCTAssertEqual(unauthorizedCount, 1)
    }

    func testChatModelAmbiguousAcknowledgementWithConsumedStatusNeverRestoresOrRepostsAction() async {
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
        let consumed = GenerationSnapshot(handle: handle, state: .streaming)
        let repository = ChatFeatureRepositoryDouble(
            recoverableSnapshots: [pending],
            interactionError: .invalidResponse,
            reconciliationSequence: [handle: [pending, consumed]],
            resumeFailure: .transport("stream unavailable"),
            resumeFailureCall: 2
        )
        let model = makeInteractionChatModel(handle: handle, repository: repository)
        await model.loadIfNeeded()
        for _ in 0..<100 {
            if !model.isStreaming { break }
            await Task.yield()
        }

        model.respondToInteraction(answer: "Yes")
        for _ in 0..<200 {
            if model.errorMessage?.contains("response was submitted") == true { break }
            await Task.yield()
        }

        let responsesAfterFailure = await repository.interactionResponseCount()
        XCTAssertEqual(responsesAfterFailure, 1)
        XCTAssertNil(model.generationSnapshot?.pendingInteraction)
        XCTAssertFalse(model.isRespondingToInteraction)
        XCTAssertFalse(model.isStreaming)

        model.respondToInteraction(answer: "Yes")
        model.retryRecovery()
        for _ in 0..<100 {
            if await repository.resumedGenerationHandles().count == 3 { break }
            await Task.yield()
        }

        let responsesAfterRecovery = await repository.interactionResponseCount()
        XCTAssertEqual(responsesAfterRecovery, 1, "Authoritative consumed status must prevent any second response POST")
    }

    func testChatModelAmbiguousConsumedInteractionAttachCancellationStaysRecoverable() async {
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
        let consumed = GenerationSnapshot(handle: handle, state: .streaming)
        let repository = ChatFeatureRepositoryDouble(
            recoverableSnapshots: [pending],
            interactionError: .invalidResponse,
            reconciliationSequence: [handle: [pending, consumed]],
            resumeCancellationCall: 2
        )
        let model = makeInteractionChatModel(handle: handle, repository: repository)
        await model.loadIfNeeded()
        for _ in 0..<100 {
            if !model.isStreaming { break }
            await Task.yield()
        }

        model.respondToInteraction(answer: "Yes")
        for _ in 0..<200 {
            if model.errorMessage?.contains("response was submitted") == true { break }
            await Task.yield()
        }

        let responseCount = await repository.interactionResponseCount()
        XCTAssertEqual(responseCount, 1)
        XCTAssertNil(model.generationSnapshot?.pendingInteraction)
        XCTAssertFalse(model.isRespondingToInteraction)
        XCTAssertFalse(model.isStreaming)

        model.respondToInteraction(answer: "Yes")
        model.retryRecovery()
        for _ in 0..<100 {
            if await repository.resumedGenerationHandles().count == 3 { break }
            await Task.yield()
        }
        let responseCountAfterRecovery = await repository.interactionResponseCount()
        XCTAssertEqual(responseCountAfterRecovery, 1)
    }

    func testChatModelAmbiguousConsumedInteractionStreamCancellationStaysRecoverable() async {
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
        let consumed = GenerationSnapshot(handle: handle, state: .streaming)
        let repository = ChatFeatureRepositoryDouble(
            recoverableSnapshots: [pending],
            interactionError: .invalidResponse,
            reconciliationSequence: [handle: [pending, consumed]],
            streamCancellationCall: 2
        )
        let model = makeInteractionChatModel(handle: handle, repository: repository)
        await model.loadIfNeeded()
        for _ in 0..<100 {
            if !model.isStreaming { break }
            await Task.yield()
        }

        model.respondToInteraction(answer: "Yes")
        for _ in 0..<200 {
            if model.errorMessage?.contains("response was submitted") == true { break }
            await Task.yield()
        }

        let responseCountAfterSubmission = await repository.interactionResponseCount()
        XCTAssertEqual(responseCountAfterSubmission, 1)
        XCTAssertNil(model.generationSnapshot?.pendingInteraction)
        XCTAssertFalse(model.isRespondingToInteraction)
        XCTAssertFalse(model.isStreaming)

        model.respondToInteraction(answer: "Yes")
        model.retryRecovery()
        for _ in 0..<100 {
            if await repository.resumedGenerationHandles().count == 3 { break }
            await Task.yield()
        }
        let responseCountAfterRetry = await repository.interactionResponseCount()
        XCTAssertEqual(responseCountAfterRetry, 1)
    }
}
