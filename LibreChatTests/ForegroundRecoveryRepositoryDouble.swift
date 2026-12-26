import LibreChatDomain
import LibreChatProtocol
import XCTest
@testable import LibreChat

actor ForegroundRecoveryRepositoryDouble: ChatFeatureRepository {
    private var messagePages: [[ChatMessage]]
    private var followUpSnapshots: [FollowUpQueueSnapshot]
    private let streams: [GenerationHandle: [GenerationSnapshot]]
    private let reconciliations: [GenerationHandle: GenerationSnapshot]
    private var resumedHandles: [GenerationHandle] = []
    private var streamedHandles: [GenerationHandle] = []
    private var reconciledHandles: [GenerationHandle] = []
    private var drafts: [ConversationID: String] = [:]

    init(
        messagePages: [[ChatMessage]] = [[]],
        streams: [GenerationHandle: [GenerationSnapshot]] = [:],
        reconciliations: [GenerationHandle: GenerationSnapshot] = [:],
        followUpSnapshots: [FollowUpQueueSnapshot] = []
    ) {
        self.messagePages = messagePages
        self.followUpSnapshots = followUpSnapshots
        self.streams = streams
        self.reconciliations = reconciliations
    }

    func resumedGenerationHandles() -> [GenerationHandle] { resumedHandles }
    func streamedGenerationHandles() -> [GenerationHandle] { streamedHandles }
    func reconciledGenerationHandles() -> [GenerationHandle] { reconciledHandles }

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
            title: "Conversation",
            target: ConversationTarget(endpoint: "agents", agentID: "agent")
        )
    }
    func cachedMessages(conversationID: ConversationID) -> [ChatMessage] { [] }
    func messages(conversationID: ConversationID) -> [ChatMessage] {
        guard !messagePages.isEmpty else { return [] }
        if messagePages.count == 1 { return messagePages[0] }
        return messagePages.removeFirst()
    }
    func searchConversations(query: String, cursor: String?, limit: Int) -> ConversationPage {
        ConversationPage(conversations: [])
    }
    func searchMessages(query: String) -> MessageSearchPage { MessageSearchPage(results: []) }
    func availableChatTargets() -> [ChatTargetOption] { [] }
    func targetCatalog(recentOptionID: String?) -> TargetCatalogSnapshot {
        TargetCatalogSnapshot(
            profileID: ServerProfileID(rawValue: "profile"),
            accountID: AccountID(rawValue: "account"),
            fetchedAt: Date(timeIntervalSince1970: 0),
            options: [],
            agentDiscoveryStatus: .notSupported
        )
    }
    func createConversation(title: String, target: ConversationTarget) -> Conversation {
        Conversation(id: ConversationID(localDraftID: UUID()), title: title, target: target)
    }
    func delete(id: ConversationID) {}

    func send(_ request: ChatRequest) throws -> ChatSendOutcome {
        throw LibreChatProtocolError.unsupported("Not used by this test.")
    }
    func snapshots(for handle: GenerationHandle) -> AsyncThrowingStream<GenerationSnapshot, Error> {
        streamedHandles.append(handle)
        let snapshots = streams[handle] ?? []
        return AsyncThrowingStream(
            GenerationSnapshot.self,
            bufferingPolicy: .unbounded
        ) { continuation in
            for snapshot in snapshots { continuation.yield(snapshot) }
            continuation.finish()
        }
    }
    func resume(_ generation: GenerationHandle) { resumedHandles.append(generation) }
    func reconcile(_ generation: GenerationHandle) throws -> GenerationSnapshot {
        reconciledHandles.append(generation)
        guard let snapshot = reconciliations[generation] else {
            throw LibreChatProtocolError.unsupported("No reconciliation fixture was installed.")
        }
        return snapshot
    }
    func recoverActiveGenerations() -> [GenerationSnapshot] { [] }
    func stop(_ generation: GenerationHandle) {}

    func saveMessageEdit(_ request: MessageEditRequest) throws -> MessageEditResult {
        throw MessageEditPresentationError.unavailable
    }

    func respond(
        to interaction: PendingInteraction,
        handle: GenerationHandle,
        toolResolutions: [ToolApprovalResolution]?,
        answer: String?,
        batchAnswers: [String: String]?
    ) -> GenerationSnapshot { GenerationSnapshot(handle: handle, state: .streaming) }
    func recoverableGenerations() -> [GenerationSnapshot] { [] }
    func followUpQueue(conversationID: ConversationID) throws -> FollowUpQueueSnapshot {
        guard !followUpSnapshots.isEmpty else { throw FollowUpQueueError.invalidTransition }
        let snapshot = followUpSnapshots.count == 1
            ? followUpSnapshots[0]
            : followUpSnapshots.removeFirst()
        guard snapshot.namespace.conversationID == conversationID else {
            throw FollowUpQueueError.contextMismatch
        }
        return snapshot
    }
    func draft(conversationID: ConversationID) -> String { drafts[conversationID] ?? "" }
    func saveDraft(_ text: String, conversationID: ConversationID, accountID: AccountID) {
        drafts[conversationID] = text
    }
}
