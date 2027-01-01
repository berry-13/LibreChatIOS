import LibreChatDomain
import LibreChatProtocol
import XCTest
@testable import LibreChat

actor ChatFeatureRepositoryDouble: ChatFeatureRepository {
    private let sendError: LibreChatProtocolError?
    private let sendOutcome: ChatSendOutcome?
    private let serverMessages: [ChatMessage]
    private let messagesError: LibreChatProtocolError?
    private let reconciliations: [GenerationHandle: GenerationSnapshot]
    private var reconciliationSequence: [GenerationHandle: [GenerationSnapshot]]
    private let streamSnapshots: [GenerationHandle: [GenerationSnapshot]]
    private let reconciliationError: LibreChatProtocolError?
    private let recoverableSnapshots: [GenerationSnapshot]
    private let interactionError: LibreChatProtocolError?
    private let resumeFailure: LibreChatProtocolError?
    private let resumeFailureCall: Int?
    private let resumeCancellationCall: Int?
    private let streamCancellationCall: Int?
    private let keepsStreamsOpen: Bool
    private var sends = 0
    private var interactionHandles: [GenerationHandle] = []
    private var drafts: [ConversationID: String] = [:]
    private var resumedHandles: [GenerationHandle] = []
    private var streamedHandles: [GenerationHandle] = []
    private var artifactRequests: [ArtifactEditRequest] = []
    private var streamContinuations: [
        GenerationHandle: AsyncThrowingStream<GenerationSnapshot, Error>.Continuation
    ] = [:]
    private var followUpSnapshot: FollowUpQueueSnapshot?
    private var holdsFollowUpDrain = false
    private var holdsMessages = false
    private var holdsFollowUpQueue = false
    private var holdsStoredFollowUp = false

    init(sendError: LibreChatProtocolError, recoverableSnapshots: [GenerationSnapshot] = []) {
        self.sendError = sendError
        sendOutcome = nil
        serverMessages = []
        messagesError = nil
        reconciliations = [:]
        streamSnapshots = [:]
        reconciliationError = nil
        reconciliationSequence = [:]
        self.recoverableSnapshots = recoverableSnapshots
        interactionError = nil
        resumeFailure = nil
        resumeFailureCall = nil
        resumeCancellationCall = nil
        streamCancellationCall = nil
        keepsStreamsOpen = false
    }

    init(
        sendOutcome: ChatSendOutcome,
        serverMessages: [ChatMessage] = [],
        messagesError: LibreChatProtocolError? = nil,
        reconciliations: [GenerationHandle: GenerationSnapshot] = [:],
        streamSnapshots: [GenerationHandle: [GenerationSnapshot]] = [:],
        reconciliationError: LibreChatProtocolError? = nil,
        keepsStreamsOpen: Bool = false
    ) {
        sendError = nil
        self.sendOutcome = sendOutcome
        self.serverMessages = serverMessages
        self.messagesError = messagesError
        self.reconciliations = reconciliations
        self.streamSnapshots = streamSnapshots
        self.reconciliationError = reconciliationError
        reconciliationSequence = [:]
        recoverableSnapshots = []
        interactionError = nil
        resumeFailure = nil
        resumeFailureCall = nil
        resumeCancellationCall = nil
        streamCancellationCall = nil
        self.keepsStreamsOpen = keepsStreamsOpen
    }

    init(
        recoverableSnapshots: [GenerationSnapshot],
        interactionError: LibreChatProtocolError? = nil,
        reconciliations: [GenerationHandle: GenerationSnapshot] = [:],
        reconciliationError: LibreChatProtocolError? = nil,
        reconciliationSequence: [GenerationHandle: [GenerationSnapshot]] = [:],
        resumeFailure: LibreChatProtocolError? = nil,
        resumeFailureCall: Int? = nil,
        resumeCancellationCall: Int? = nil,
        streamCancellationCall: Int? = nil,
        serverMessages: [ChatMessage] = []
    ) {
        sendError = nil
        sendOutcome = nil
        self.serverMessages = serverMessages
        messagesError = nil
        self.reconciliations = reconciliations
        streamSnapshots = [:]
        self.reconciliationError = reconciliationError
        self.reconciliationSequence = reconciliationSequence
        self.recoverableSnapshots = recoverableSnapshots
        self.interactionError = interactionError
        self.resumeFailure = resumeFailure
        self.resumeFailureCall = resumeFailureCall
        self.resumeCancellationCall = resumeCancellationCall
        self.streamCancellationCall = streamCancellationCall
        keepsStreamsOpen = false
    }

    func sendCount() -> Int { sends }
    func savedDraft(conversationID: ConversationID) -> String { drafts[conversationID] ?? "" }
    func resumedGenerationHandles() -> [GenerationHandle] { resumedHandles }
    func streamedGenerationHandles() -> [GenerationHandle] { streamedHandles }
    func interactionResponseCount() -> Int { interactionHandles.count }
    func interactionResponseHandles() -> [GenerationHandle] { interactionHandles }
    func artifactUpdateCount() -> Int { artifactRequests.count }
    func seedFollowUpQueue(_ snapshot: FollowUpQueueSnapshot) { followUpSnapshot = snapshot }
    func holdFollowUpDrain(_ holds: Bool) { holdsFollowUpDrain = holds }
    func holdMessages(_ holds: Bool) { holdsMessages = holds }
    func holdFollowUpQueue(_ holds: Bool) { holdsFollowUpQueue = holds }
    func holdStoredFollowUp(_ holds: Bool) { holdsStoredFollowUp = holds }
    func endStream(of handle: GenerationHandle, with snapshot: GenerationSnapshot) {
        streamContinuations[handle]?.yield(snapshot)
        streamContinuations.removeValue(forKey: handle)?.finish()
    }
    func finishStreams() {
        streamContinuations.values.forEach { $0.finish() }
        streamContinuations.removeAll()
    }

    func cachedConversations(limit: Int) -> ConversationPage? { nil }
    func conversations(cursor: String?, limit: Int) -> ConversationPage {
        ConversationPage(conversations: [])
    }
    func archivedConversations(cursor: String?, limit: Int) -> ConversationPage {
        ConversationPage(conversations: [])
    }
    func conversation(id: ConversationID) throws -> Conversation {
        Conversation(
            id: id,
            title: "Test",
            target: ConversationTarget(endpoint: "agents", agentID: "agent")
        )
    }
    func cachedMessages(conversationID: ConversationID) -> [ChatMessage] { [] }
    func messages(conversationID: ConversationID) async throws -> [ChatMessage] {
        while holdsMessages { try await Task.sleep(for: .milliseconds(5)) }
        if let messagesError { throw messagesError }
        return serverMessages
    }
    func searchConversations(query: String, cursor: String?, limit: Int) -> ConversationPage {
        ConversationPage(conversations: [])
    }
    func searchMessages(query: String) -> MessageSearchPage {
        MessageSearchPage(results: [])
    }
    func availableChatTargets() -> [ChatTargetOption] { [] }
    func createConversation(title: String, target: ConversationTarget) -> Conversation {
        Conversation(id: ConversationID(localDraftID: UUID()), title: title, target: target)
    }
    func delete(id: ConversationID) {}

    private var duringSend: (@Sendable () async -> Void)?
    private var duringEnqueue: (@Sendable () async -> Void)?

    func whileSending(_ action: @escaping @Sendable () async -> Void) { duringSend = action }
    func whileEnqueueing(_ action: @escaping @Sendable () async -> Void) { duringEnqueue = action }

    private var holdsQueuedTurns = false

    /// The server takes queued messages instead of not knowing the request.
    func acceptQueuedTurns() { holdsQueuedTurns = true }

    func enqueueQueuedTurn(_ request: QueuedTurnRequest) async throws -> QueuedTurnReceipt {
        let action = duringEnqueue
        duringEnqueue = nil
        await action?()
        guard holdsQueuedTurns else { throw QueuedTurnFailure.unsupported }
        return QueuedTurnReceipt(
            queuedTurnID: "queued", clientRequestID: request.clientRequestID,
            conversationID: request.conversationID, parentMessageID: request.parentMessageID,
            text: request.text, status: .queued, revision: 1, createdAt: "", updatedAt: ""
        )
    }

    func send(_ request: ChatRequest) async throws -> ChatSendOutcome {
        let action = duringSend
        duringSend = nil
        await action?()
        // A real request notices that its task was cancelled and reports that.
        if action != nil { try Task.checkCancellation() }
        sends += 1
        if let sendOutcome { return sendOutcome }
        guard let sendError else { throw LibreChatProtocolError.invalidResponse }
        throw sendError
    }
    func snapshots(for handle: GenerationHandle) -> AsyncThrowingStream<GenerationSnapshot, Error> {
        streamedHandles.append(handle)
        let snapshots = streamSnapshots[handle] ?? []
        let pair = AsyncThrowingStream<GenerationSnapshot, Error>.makeStream()
        for snapshot in snapshots { pair.continuation.yield(snapshot) }
        if streamedHandles.count == streamCancellationCall {
            pair.continuation.finish(throwing: CancellationError())
        } else if keepsStreamsOpen {
            streamContinuations[handle] = pair.continuation
        } else {
            pair.continuation.finish()
        }
        return pair.stream
    }
    func resume(_ generation: GenerationHandle) throws {
        resumedHandles.append(generation)
        if let resumeCancellationCall,
           resumedHandles.count == resumeCancellationCall {
            throw CancellationError()
        }
        if let resumeFailure,
           resumedHandles.count == resumeFailureCall {
            throw resumeFailure
        }
    }
    func reconcile(_ generation: GenerationHandle) throws -> GenerationSnapshot {
        if let reconciliationError { throw reconciliationError }
        if var snapshots = reconciliationSequence[generation], !snapshots.isEmpty {
            let snapshot = snapshots.removeFirst()
            reconciliationSequence[generation] = snapshots
            return snapshot
        }
        return reconciliations[generation] ?? GenerationSnapshot(handle: generation, state: .reconciling)
    }
    func recoverActiveGenerations() -> [GenerationSnapshot] { [] }
    func stop(_ generation: GenerationHandle) {}

    func saveMessageEdit(_ request: MessageEditRequest) throws -> MessageEditResult {
        throw MessageEditPresentationError.unavailable
    }

    func updateArtifact(_ request: ArtifactEditRequest) throws -> ChatMessage {
        artifactRequests.append(request)
        guard let message = serverMessages.first(where: { $0.id == request.identity.messageID }) else {
            throw ArtifactEditError.messageNotFound
        }
        return message
    }

    func respond(
        to interaction: PendingInteraction,
        handle: GenerationHandle,
        toolResolutions: [ToolApprovalResolution]?,
        answer: String?,
        batchAnswers: [String: String]?
    ) throws -> GenerationSnapshot {
        interactionHandles.append(handle)
        if let interactionError { throw interactionError }
        return GenerationSnapshot(handle: handle, state: .streaming)
    }
    func recoverableGenerations() -> [GenerationSnapshot] { recoverableSnapshots }
    func draft(conversationID: ConversationID) -> String { drafts[conversationID] ?? "" }
    func saveDraft(_ text: String, conversationID: ConversationID, accountID: AccountID) {
        drafts[conversationID] = text
    }

    func followUpQueue(conversationID: ConversationID) async throws -> FollowUpQueueSnapshot {
        while holdsFollowUpQueue { try await Task.sleep(for: .milliseconds(5)) }
        guard let followUpSnapshot,
              followUpSnapshot.namespace.conversationID == conversationID else {
            throw FollowUpQueueError.invalidConversation
        }
        return followUpSnapshot
    }

    func drainFollowUp(after signal: FollowUpGenerationSignal) async throws -> FollowUpDrainResult {
        while holdsFollowUpDrain { try await Task.sleep(for: .milliseconds(5)) }
        throw FollowUpQueueError.invalidTransition
    }

    func enqueueFollowUp(_ item: FollowUpQueueItem) async throws -> FollowUpQueueSnapshot {
        guard var snapshot = followUpSnapshot else {
            throw FollowUpQueueError.invalidConversation
        }
        var reducer = FollowUpQueueReducer(snapshot: snapshot)
        try reducer.enqueue(item)
        snapshot = reducer.snapshot
        followUpSnapshot = snapshot
        while holdsStoredFollowUp { try await Task.sleep(for: .milliseconds(5)) }
        return snapshot
    }

    func removeQueuedFollowUp(
        itemID: FollowUpQueueItemID,
        conversationID: ConversationID
    ) throws -> FollowUpQueueSnapshot {
        guard var snapshot = followUpSnapshot,
              snapshot.namespace.conversationID == conversationID else {
            throw FollowUpQueueError.invalidConversation
        }
        var reducer = FollowUpQueueReducer(snapshot: snapshot)
        try reducer.removeQueued(itemID: itemID)
        snapshot = reducer.snapshot
        followUpSnapshot = snapshot
        return snapshot
    }
}
