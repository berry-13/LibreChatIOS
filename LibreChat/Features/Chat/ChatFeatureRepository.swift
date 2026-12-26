import DesignKit
import Foundation
import LibreChatDomain
import LibreChatProtocol

/// The narrow capability surface needed by the chat presentation model.
///
/// Keeping this protocol at the feature boundary lets generation, history,
/// drafts, and pending interactions be exercised without constructing the
/// concrete LibreChat transport/cache actor.
protocol ChatFeatureRepository: ChatRepository, ConversationRepository, ConversationForkRepository, GenerationSteeringRepository, MessageEditingRepository, MessageFeedbackRepository, ArtifactRepository, GeneratedFileRepository, ChatFollowUpRepository, SpeechTranscriptionRepository, SpeechSynthesisRepository, SkillRepository, QueuedTurnRepository {
    func branchResponse(_ source: ChatMessage, agentID: String, accountID: AccountID) async throws -> MessageID
    func respond(
        to interaction: PendingInteraction,
        handle: GenerationHandle,
        toolResolutions: [ToolApprovalResolution]?,
        answer: String?,
        batchAnswers: [String: String]?
    ) async throws -> GenerationSnapshot
    func recoverableGenerations() async throws -> [GenerationSnapshot]
    func draft(conversationID: ConversationID) async -> String
    func saveDraft(_ text: String, conversationID: ConversationID, accountID: AccountID) async
    /// The composer's thinking control for a target, or nil when it offers none.
    func thinkingSetting(for target: ConversationTarget) async throws -> ReasoningSetting?
    /// What the composer's code approval and workspace controls read; nil when it offers neither.
    func codeComposerContext(for conversation: LibreChatDomain.Conversation, addedAgentID: String?) async -> CodeComposerContext?
    func setCodeApprovalMode(_ mode: CodeApprovalMode, conversationID: ConversationID) async throws
    func rememberCodeApprovalMode(_ mode: CodeApprovalMode) async
    func codeEnvironmentStatus(id: String) async throws -> CodeEnvironmentStatus
    func rememberCodeWorkspace(_ selection: CodeWorkspaceSelection, agentIds: [String]) async
    func replaceCodeDecision(conversationID: ConversationID, from: [CodeWorkspaceSelection], to: [CodeWorkspaceSelection]) async throws -> LibreChatCodeWorkspaceAPI.DecisionResponse
}

/// Feature doubles that do not exercise steering remain intentionally
/// source-compatible. Production uses LibreChatRepository's exact v2
/// implementation; an unimplemented feature boundary fails closed.
extension ChatFeatureRepository {
    func branchResponse(_ source: ChatMessage, agentID: String, accountID: AccountID) async throws -> MessageID {
        throw CancellationError()
    }
    func codeComposerContext(for conversation: LibreChatDomain.Conversation, addedAgentID: String?) async -> CodeComposerContext? { nil }
    func setCodeApprovalMode(_ mode: CodeApprovalMode, conversationID: ConversationID) async throws {}
    func rememberCodeApprovalMode(_ mode: CodeApprovalMode) async {}
    func codeEnvironmentStatus(id: String) async throws -> CodeEnvironmentStatus { throw CancellationError() }
    func rememberCodeWorkspace(_ selection: CodeWorkspaceSelection, agentIds: [String]) async {}
    func replaceCodeDecision(conversationID: ConversationID, from: [CodeWorkspaceSelection], to: [CodeWorkspaceSelection]) async throws -> LibreChatCodeWorkspaceAPI.DecisionResponse {
        throw CancellationError()
    }
    func thinkingSetting(for target: ConversationTarget) async throws -> ReasoningSetting? {
        nil
    }

    func skillInvocationCatalog(
        for target: ConversationTarget
    ) async throws -> SkillInvocationCatalog {
        throw SkillInvocationError.unavailable
    }

    func speechCapabilities() async throws -> SpeechCapabilities {
        SpeechCapabilities(supportsSpeechToText: false, supportsTextToSpeech: false)
    }

    func transcribe(_ request: SpeechTranscriptionRequest) async throws -> SpeechTranscription {
        throw LibreChatProtocolError.unsupported("Speech-to-text is unavailable.")
    }

    func updateMessageFeedback(
        _ request: MessageFeedbackRequest
    ) async throws -> MessageFeedbackResult {
        throw MessageFeedbackError.unavailable
    }

    func fork(_ request: ConversationForkRequest) async throws -> ConversationForkResult {
        throw ConversationForkValidationError.invalidResponse
    }

    func submitSteer(
        _ request: GenerationSteerRequest
    ) async throws -> GenerationSteerSubmissionOutcome {
        throw GenerationSteeringError.protocolMismatch
    }

    func cancelSteer(
        _ request: GenerationSteerControlRequest
    ) async throws -> GenerationSteerCancelOutcome {
        throw GenerationSteeringError.protocolMismatch
    }

    func armSteer(
        _ request: GenerationSteerControlRequest
    ) async throws -> GenerationSteerArmOutcome {
        throw GenerationSteeringError.protocolMismatch
    }

    func followUpQueue(conversationID: ConversationID) async throws -> FollowUpQueueSnapshot {
        throw FollowUpQueueError.invalidTransition
    }

    func enqueueFollowUp(_ item: FollowUpQueueItem) async throws -> FollowUpQueueSnapshot {
        throw FollowUpQueueError.invalidTransition
    }

    func editQueuedFollowUp(
        itemID: FollowUpQueueItemID,
        conversationID: ConversationID,
        text: String
    ) async throws -> FollowUpQueueSnapshot {
        throw FollowUpQueueError.invalidTransition
    }

    func removeQueuedFollowUp(
        itemID: FollowUpQueueItemID,
        conversationID: ConversationID
    ) async throws -> FollowUpQueueSnapshot {
        throw FollowUpQueueError.invalidTransition
    }

    func drainFollowUp(after signal: FollowUpGenerationSignal) async throws -> FollowUpDrainResult {
        throw FollowUpQueueError.invalidTransition
    }

    func followUpAdmissionProof(
        for attempt: FollowUpAdmissionAttempt
    ) async throws -> FollowUpAdmissionProof? {
        nil
    }

    func recoverableSteerBatches(
        conversationID: ConversationID
    ) async throws -> [RecoverableSteerBatch] {
        []
    }

    func acknowledgeRecoverableSteers(
        handle: GenerationHandle,
        identities: Set<RecoverableSteerIdentity>
    ) async throws -> RecoverableSteerBatch? {
        nil
    }

    func discardRecoverableSteer(
        _ request: RecoverableSteerDiscardRequest
    ) async throws -> RecoverableSteerDiscardOutcome {
        throw RecoverableSteerDiscardError.sourceNotRecoverable
    }
}

extension LibreChatRepository: ChatFeatureRepository {}

/// Server-owned queued turns. A repository without them reports them
/// unsupported, so follow-ups stay in the local queue.
protocol QueuedTurnRepository {
    func enqueueQueuedTurn(_ request: QueuedTurnRequest) async throws -> QueuedTurnReceipt
    func queuedTurns(conversationID: ConversationID, knownRequestIDs: [String]) async throws -> [QueuedTurnReceipt]
    func cancelQueuedTurn(id: String) async throws -> QueuedTurnReceipt
    /// The run the server started for an admitted turn, nil once it is gone.
    func queuedTurnGeneration(conversationID: ConversationID, generationCreatedAt: Int64) async throws -> GenerationSnapshot?
}

extension QueuedTurnRepository {
    func enqueueQueuedTurn(_ request: QueuedTurnRequest) async throws -> QueuedTurnReceipt {
        throw QueuedTurnFailure.unsupported
    }

    func queuedTurns(conversationID: ConversationID, knownRequestIDs: [String]) async throws -> [QueuedTurnReceipt] {
        throw QueuedTurnFailure.unsupported
    }

    func cancelQueuedTurn(id: String) async throws -> QueuedTurnReceipt {
        throw QueuedTurnFailure.unsupported
    }

    func queuedTurnGeneration(conversationID: ConversationID, generationCreatedAt: Int64) async throws -> GenerationSnapshot? {
        nil
    }
}
