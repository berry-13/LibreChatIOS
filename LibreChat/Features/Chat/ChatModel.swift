import DesignKit
import Foundation
import LibreChatDomain
import LibreChatProtocol
import Observation

@MainActor
@Observable
final class ChatModel {
    /// Immutable, view-facing projection of the complete authoritative graph.
    ///
    /// `messages` remains the complete history needed for safety-sensitive
    /// mutations, while this is the only branch projection the chat surface
    /// needs to observe. Keeping it materialized prevents every body pass from
    /// rebuilding `MessageTree` while a response is streaming.
    struct ChatRenderProjection: Equatable {
        let revision: UInt64
        let isStructurallyValid: Bool
        let visibleEntries: [MessageTree.BranchEntry]
        let visibleMessages: [ChatMessage]
        let visibleMessageCount: Int
        let lastVisibleMessageID: MessageID?
        let lastVisiblePlainTextRevision: UInt64
        let lastVisiblePlainText: String?

        static let empty = ChatRenderProjection(
            revision: 0,
            isStructurallyValid: true,
            visibleEntries: [],
            visibleMessages: [],
            visibleMessageCount: 0,
            lastVisibleMessageID: nil,
            lastVisiblePlainTextRevision: 0,
            lastVisiblePlainText: nil
        )
    }

    /// The view-level polling task must observe ownership changes even when a
    /// pending card retains the same backing `file_id`. The coordinator then
    /// cancels the former owner before polling the replacement card.
    struct GeneratedFilePreviewPollingSignature: Hashable {
        let fileID: String
        let identity: GeneratedFileIdentity
        let messageID: MessageID
        let conversationID: ConversationID
    }

    enum SearchResultFocusOutcome: Equatable {
        case focused(MessageID)
        /// It may still come with the messages that are on their way.
        case notLoaded
        case unavailable
    }

    struct MessageEditOperationKey: Equatable {
        let id: UUID
        let profileID: ServerProfileID
        let accountID: AccountID
        let conversationID: ConversationID
        let coordinate: MessageTextCoordinate
        let baselineText: String
    }

    struct MessageFeedbackOperationKey: Equatable {
        let id: UUID
        let profileID: ServerProfileID
        let accountID: AccountID
        let conversationID: ConversationID
        let messageID: MessageID
        let baselineFeedback: MessageFeedback?
        let submittedFeedback: MessageFeedback?
    }

    /// One artifact source mutation owns the conversation until its server
    /// result is known. This prevents a second Save or a new generation from
    /// racing the source/content comparison used by LibreChat's artifact API.
    struct ArtifactEditOperationKey: Equatable {
        let id: UUID
        let profileID: ServerProfileID
        let accountID: AccountID
        let conversationID: ConversationID
        let artifact: ParsedArtifact
    }

    enum SnapshotCancellationPolicy {
        /// Lifecycle detachment, profile switching, and explicit operation
        /// replacement own the next recovery step.
        case lifecycleOwnsRecovery
        /// A human response was already consumed by LibreChat. Cancelling the
        /// replacement stream must leave a visible Resume path and must never
        /// restore or repost that response.
        case acknowledgedInteraction
    }

    struct PromptResubmitOperationKey: Equatable {
        let id: UUID
        let profileID: ServerProfileID
        let accountID: AccountID
        let conversationID: ConversationID
        let sourceMessageID: MessageID
        let sourceParentMessageID: MessageID?
        let baselineText: String
        let submittedText: String
        let clientRequestID: UUID
        let clientMessageID: MessageID
    }

    struct ResponseRegenerationOperationKey: Equatable {
        let id: UUID
        let profileID: ServerProfileID
        let accountID: AccountID
        let conversationID: ConversationID
        let conversationTarget: ConversationTarget
        let sourceUserMessage: ChatMessage
        let sourceParentMessageID: MessageID?
        let targetAssistantMessage: ChatMessage
        let preAdmissionAssistantSiblingIDs: Set<MessageID>
        let preservedTargetSubtree: [ChatMessage]
        let clientRequestID: UUID
        let clientMessageID: MessageID
    }

    struct InteractionSubmissionKey: Hashable {
        let handle: GenerationHandle
        let interaction: PendingInteraction
    }

    struct SteeringOperationKey: Equatable {
        enum Kind: Equatable {
            case submit(clientSteerID: String)
            case cancel(steerID: String, clientSteerID: String)
            case arm(steerID: String, clientSteerID: String)
        }

        let id: UUID
        let handle: GenerationHandle
        let kind: Kind
    }

    struct UncertainSteeringKey: Equatable {
        let handle: GenerationHandle
        let clientSteerID: String
        let steerID: String?
    }

    struct ConversationForkOperationKey: Equatable {
        let id: UUID
        let profileID: ServerProfileID
        let accountID: AccountID
        let sourceConversationID: ConversationID
        let targetMessageID: MessageID
    }

    struct FollowUpOperationKey: Equatable {
        enum Kind: Equatable {
            case enqueueDraft(source: GenerationHandle)
            case remove(FollowUpQueueItemID)
            case retry(FollowUpQueueItemID, source: GenerationHandle)
            case enqueueRecovery(handle: GenerationHandle, identity: RecoverableSteerIdentity)
            case discardRecovery(handle: GenerationHandle, identity: RecoverableSteerIdentity)
        }

        let id: UUID
        let profileID: ServerProfileID
        let accountID: AccountID
        let conversationID: ConversationID
        let kind: Kind
    }

    struct FollowUpSourceContext {
        let handle: GenerationHandle
        let userMessageID: MessageID
    }

    enum State: Equatable {
        case idle
        case loading
        case loaded
        case failed(String)
    }

    enum RoutingState: Equatable {
        case unverified
        case hydrating
        case authoritative
        case unavailable
    }

    enum HistoryState: Equatable {
        case notCurrent
        case loading
        case authoritative
        case cached
        case cachedAfterFailure
        case unavailable
    }

    var conversation: LibreChatDomain.Conversation
    let profileID: ServerProfileID
    let accountID: AccountID
    let repository: any ChatFeatureRepository
    let uploadManager: UploadManager?
    let canGenerateRemotely: @MainActor () -> Bool
    let canUseSkillsRemotely: @MainActor () -> Bool
    let compatibilityWarning: @MainActor () -> String?
    let now: @MainActor () -> Date
    let onUnauthorized: @MainActor () async -> Void
    let onConversationIdentityChanged: @MainActor (ConversationID, LibreChatDomain.Conversation) -> Void

    var state: State = .idle
    var messages: [ChatMessage] = [] {
        didSet {
            guard oldValue != messages else { return }
            // Streaming fast path: a delta that only grows the text of the
            // final message (identity, structure, and count unchanged) can
            // update just that render entry. Rebuilding the whole message
            // tree per token made long conversations janky.
            if isStreaming,
               oldValue.count == messages.count,
               oldValue.dropLast() == messages.dropLast(),
               let lastOld = oldValue.last,
               let lastNew = messages.last,
               lastNew.isStreamingTextGrowth(of: lastOld) {
                applyStreamingTextUpdate(lastNew)
            } else {
                rebuildChatRenderProjection()
            }
        }
    }
    var generationSnapshot: GenerationSnapshot?
    var isStreaming = false {
        didSet {
            // Leaving streaming requires one authoritative projection rebuild:
            // the streaming fast path skips tree maintenance by design.
            if oldValue, !isStreaming {
                rebuildChatRenderProjection()
            }
        }
    }
    var isStopping = false
    var isRespondingToInteraction = false
    var isShowingCache = false
    var uploads: [PendingUpload] = [] {
        // Files handed back by a queue can be what a pending message waits for.
        didSet { sendPendingDraft() }
    }
    /// Picks still being loaded and prepared, before they become uploads.
    var preparingAttachments: [UUID] = []
    /// Files being checked for a new model. A message waits for the answer.
    var uploadMoves = 0
    var lastUploadMove: Task<Void, Never>?
    var preparingAttachmentCount: Int { preparingAttachments.count }
    var attachmentPreparation: Task<Void, Never>?
    var attachmentLoads: [UUID: Task<PickedAttachment, Error>] = [:]
    /// Files of a message on its way. They leave the message box at once, so
    /// nobody can delete one while the server is reading it.
    var sendingUploadIDs: Set<UUID> = []
    /// Taken out by the person; the upload manager may still report them once.
    var removedUploadIDs: Set<UUID> = []
    var routingState: RoutingState
    var historyState: HistoryState
    var isDraftLoaded = false
    var branchSelection: [MessageTree.BranchParent: MessageID] = [:] {
        didSet {
            guard oldValue != branchSelection else { return }
            rebuildChatRenderProjection()
            if !branchSelection.isEmpty, let leaf = renderProjection.lastVisibleMessageID {
                branchMemory?.remember(leaf, for: branchMemoryKey)
            }
        }
    }
    /// Set by the chat screen; nil keeps the newest branch on open.
    var branchMemory: ViewedBranchMemory?
    var branchMemoryKey: String {
        "\(profileID.rawValue)|\(accountID.rawValue)|\(conversation.id.rawValue)"
    }
    var renderProjection = ChatRenderProjection.empty
    var followUpQueue: FollowUpQueueSnapshot?
    var recoverableSteerBatches: [RecoverableSteerBatch] = []
    var skillCatalog: SkillInvocationCatalog?
    var isLoadingSkills = false
    // A repeat choice belongs to this open chat and this target only. Never
    // restore an extra recipient from a draft or a saved parallel answer.
    var keepsComparing = false
    var comparison: ChatTargetOption? {
        didSet { keepsComparing = false }
    }
    // A resumed stream gets a new operation ID but keeps its generation handle.
    var admittedComparison: (handle: GenerationHandle, target: ConversationTarget)?
    var runningComparison: ConversationTarget? {
        guard let admittedComparison, admittedComparison.handle == activeGeneration else { return nil }
        return admittedComparison.target
    }
    var comparisonAgentID: String? { (runningComparison ?? comparison?.target)?.agentID }
    var codeComparisonAgentID: String?
    var selectedSkillNames: [String] = []
    /// The composer's thinking control for the current target; nil hides it.
    var thinkingSetting: ReasoningSetting?
    /// A level picked for the next turn only. Later turns on that branch
    /// inherit it from the sent message, as the server runs them.
    var pendingReasoning: ReasoningOverride?
    /// What the composer's code approval and workspace controls read for this chat.
    var codeContext: CodeComposerContext?
    /// The target `codeContext` was resolved for; another target's state is never sent.
    var codeApprovalTarget: ConversationTarget?
    /// The target whose context is still loading; a saved agent's chat waits for it.
    var codeContextPendingTarget: ConversationTarget?
    /// Live status of the machines the chat's agents need, by environment id.
    var codeStatuses: [String: CodeEnvironmentStatusSnapshot] = [:]
    /// A move, attach or detach of the saved decision is in flight; sends wait for it.
    var isReplacingCodeDecision = false
    /// A transition whose outcome is unknown, re-read from the server before sending again.
    var codeDecisionRecovery: CodeDecisionRecovery?
    /// Workspaces picked for a pending move, by machine, for the chat they were picked in.
    var codeMoveChoices: (conversationID: ConversationID, workspaces: [String: CodeWorkspaceSelection])?
    /// The latest approval-mode save; the next one waits for it, so saves land in pick order.
    var codeApprovalSave: Task<Void, Never>?
    /// The target `thinkingSetting` was resolved for.
    var thinkingSettingTarget: ConversationTarget?
    var draft = "" {
        didSet { if draft != oldValue { draftAsSaved = nil } }
    }
    /// The chat whose saved draft is just what is shown. Another window may have
    /// written more since, so it is not saved again until it is edited.
    @ObservationIgnored var draftAsSaved: ConversationID?
    /// Messages on their way into a queue. The saved draft keeps them until the
    /// queue holds them, so closing the app at that moment loses nothing.
    @ObservationIgnored var textsOnTheirWay: [String] = []
    /// What this chat last wrote as its saved draft.
    @ObservationIgnored var lastKeptDraft: String?
    var errorMessage: String?
    /// Transient, auto-dismissing notice (toast). Used for rejections that
    /// must never persist as an inline error strip, file-size rejections,
    /// for example.
    var transientNotice: String?
    var skillCatalogError: String?

    var sendTask: Task<Void, Never>?
    var stopTask: Task<Void, Never>?
    var interactionTask: Task<Void, Never>?
    var draftTask: Task<Void, Never>?
    var loadAgainTask: Task<Void, Never>?
    var uploadObservationTask: Task<Void, Never>?
    var generatedFilePreviewPollingCoordinator: GeneratedFilePreviewPollingCoordinator?
    var activeGeneration: GenerationHandle?
    var activeOperationID: UUID?
    /// An unfinished reply was found while a new message was leaving.
    var recoveryPostponed = false
    var branchingMessageID: MessageID?
    var isMutatingMessage: Bool { branchingMessageID != nil || isSavingMessageEdit }
    var messageEditOperation: MessageEditOperationKey?
    var messageFeedbackOperation: MessageFeedbackOperationKey?
    var artifactEditOperation: ArtifactEditOperationKey?
    var promptResubmitOperation: PromptResubmitOperationKey?
    var responseRegenerationOperation: ResponseRegenerationOperationKey?
    var steeringOperation: SteeringOperationKey?
    var uncertainSteering: UncertainSteeringKey?
    var conversationForkOperation: ConversationForkOperationKey?
    var followUpOperation: FollowUpOperationKey?
    /// A message sent while the reply was ending. It leaves once the chat is free.
    var pendingSend: PendingSend?
    /// Follow-ups the server queued for this chat, in submission order.
    var serverQueuedTurns: [ServerQueuedTurn] = []
    /// The server answered that it has no queue here: follow-ups stay local.
    var serverQueueUnsupported = false
    var serverQueueTask: Task<Void, Never>?
    var serverQueueSuspended = false
    var uncertainConversationForkTargets: Set<MessageID> = []
    var uncertainFeedbackTargets: Set<MessageID> = []
    var optimisticUserID: MessageID?
    var optimisticAssistantID: MessageID?
    var thinkingTimes = ThinkingTimes()
    var branchSelectionBeforeOptimisticSend: [MessageTree.BranchParent: MessageID]?
    var preferredBranchFocusID: MessageID?
    var preferredBranchFallbackID: MessageID?
    /// What search has opened or the person has switched to. A reply that
    /// arrives on another branch does not take its place; asking again or
    /// changing a question does.
    var keptMessageID: MessageID?
    var stopRequested = false
    var respondingInteractionKey: InteractionSubmissionKey?
    var lastGenerationRecoverySequence: UInt64?
    var cachedMessageTree = MessageTree(messages: [])

    init(
        conversation: LibreChatDomain.Conversation,
        profileID: ServerProfileID,
        accountID: AccountID,
        repository: any ChatFeatureRepository,
        uploadManager: UploadManager?,
        canGenerate: @escaping @MainActor () -> Bool,
        canUseSkills: @escaping @MainActor () -> Bool = { false },
        compatibilityWarning: @escaping @MainActor () -> String?,
        now: @escaping @MainActor () -> Date = { Date() },
        onUnauthorized: @escaping @MainActor () async -> Void,
        onConversationIdentityChanged: @escaping @MainActor (ConversationID, LibreChatDomain.Conversation) -> Void
    ) {
        self.conversation = conversation
        self.profileID = profileID
        self.accountID = accountID
        self.repository = repository
        self.uploadManager = uploadManager
        canGenerateRemotely = canGenerate
        canUseSkillsRemotely = canUseSkills
        self.compatibilityWarning = compatibilityWarning
        self.now = now
        self.onUnauthorized = onUnauthorized
        self.onConversationIdentityChanged = onConversationIdentityChanged
        if conversation.id.isLocalDraft {
            routingState = .authoritative
            historyState = .authoritative
        } else {
            routingState = .unverified
            historyState = .notCurrent
        }
    }

    var isSavingMessageEdit: Bool { messageEditOperation != nil }
    var isSavingMessageFeedback: Bool { messageFeedbackOperation != nil }
    var isResubmittingPrompt: Bool { promptResubmitOperation != nil }
    var isRegeneratingResponse: Bool { responseRegenerationOperation != nil }
    var isSteeringMutationInProgress: Bool { steeringOperation != nil }
    var isForkingConversation: Bool { conversationForkOperation != nil }

    func respondToInteraction(
        toolResolutions: [ToolApprovalResolution]? = nil,
        answer: String? = nil,
        batchAnswers: [String: String]? = nil
    ) {
        guard let snapshot = generationSnapshot,
              let interaction = snapshot.pendingInteraction,
              snapshot.state == .awaitingApproval(interaction),
              owns(snapshot.handle),
              activeGeneration == snapshot.handle,
              !isRespondingToInteraction else { return }
        let key = InteractionSubmissionKey(
            handle: snapshot.handle,
            interaction: interaction
        )
        let operationID = activeOperationID ?? UUID()
        activeOperationID = operationID
        isRespondingToInteraction = true
        respondingInteractionKey = key
        interactionTask?.cancel()
        if interactionIsExpired(interaction, at: now()) {
            errorMessage = "This question has expired. Checking what happened…"
            interactionTask = Task { [weak self] in
                guard let self else { return }
                await reconcileAmbiguousInteractionSubmission(
                    key: key,
                    submittedInteraction: interaction,
                    operationID: operationID
                )
            }
            return
        }
        interactionTask = Task { [weak self] in
            guard let self else { return }
            let acknowledged: GenerationSnapshot
            do {
                acknowledged = try await repository.respond(
                    to: interaction,
                    handle: snapshot.handle,
                    toolResolutions: toolResolutions,
                    answer: answer,
                    batchAnswers: batchAnswers
                )
            } catch is CancellationError {
                return
            } catch {
                guard isCurrentInteractionSubmission(key, operationID: operationID) else { return }
                if error.isUnauthorized {
                    clearInteractionSubmission(key)
                    await onUnauthorized()
                    return
                }
                if error.isSafeToRetryPendingInteraction {
                    clearInteractionSubmission(key)
                    errorMessage = error.userFacingMessage
                    return
                }
                await reconcileAmbiguousInteractionSubmission(
                    key: key,
                    submittedInteraction: interaction,
                    operationID: operationID
                )
                return
            }

            do {
                try Task.checkCancellation()
                guard isCurrentInteractionSubmission(key, operationID: operationID) else { return }
                apply(acknowledged)
                isRespondingToInteraction = false
                respondingInteractionKey = nil
                isStreaming = true
                errorMessage = nil
                try await repository.resume(snapshot.handle)
                try Task.checkCancellation()
                guard activeGeneration == snapshot.handle,
                      activeOperationID == operationID else { return }
                await consumeSnapshots(
                    handle: snapshot.handle,
                    operationID: operationID,
                    cancellationPolicy: .acknowledgedInteraction
                )
            } catch is CancellationError {
                // The acknowledgement already consumed the server action.
                // Cancellation while reopening SSE is a recoverable attach
                // failure, never a reason to restore or repost the action.
                await handleAcknowledgedInteractionAttachFailure(
                    CancellationError(),
                    handle: snapshot.handle,
                    operationID: operationID
                )
                return
            } catch {
                await handleAcknowledgedInteractionAttachFailure(
                    error,
                    handle: snapshot.handle,
                    operationID: operationID
                )
            }
        }
    }

    func nonEmpty(_ value: String?) -> String? {
        guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else {
            return nil
        }
        return value
    }

    func updateMessage(id: MessageID, change: (inout ChatMessage) -> Void) {
        guard let index = messages.firstIndex(where: { $0.id == id }) else { return }
        change(&messages[index])
    }

    func owns(_ handle: GenerationHandle) -> Bool {
        handle.profileID == profileID
            && handle.accountID == accountID
            && handle.conversationID == conversation.id
    }

    func replaceGeneratedFile(_ updated: GeneratedFile) {
        for messageIndex in messages.indices {
            for contentIndex in messages[messageIndex].content.indices {
                guard case let .generatedFile(current) = messages[messageIndex].content[contentIndex]
                else { continue }
                var reducer = GeneratedFileReducer(files: [current])
                guard let merged = reducer.applyPreview(updated).first,
                      merged != current else { continue }
                messages[messageIndex].content[contentIndex] = .generatedFile(merged)
            }
        }
    }

    var pendingGeneratedFilePreviews: [GeneratedFile] {
        var seen: Set<String> = []
        return visibleMessages.lazy.flatMap(\.content).compactMap { content -> GeneratedFile? in
            guard case let .generatedFile(file) = content,
                  file.lifecycle == .pending,
                  let fileID = file.fileID,
                  !fileID.isEmpty,
                  seen.insert(fileID).inserted else { return nil }
            return file
        }
    }

    private func interactionIsExpired(_ interaction: PendingInteraction, at date: Date) -> Bool {
        switch interaction {
        case let .toolApproval(request): request.isExpired(at: date)
        case let .userQuestion(question): question.isExpired(at: date)
        case .externalAuthentication: true
        }
    }

    private func isCurrentInteractionSubmission(
        _ key: InteractionSubmissionKey,
        operationID: UUID
    ) -> Bool {
        respondingInteractionKey == key
            && activeGeneration == key.handle
            && activeOperationID == operationID
            && owns(key.handle)
    }

    private func clearInteractionSubmission(_ key: InteractionSubmissionKey) {
        guard respondingInteractionKey == key else { return }
        isRespondingToInteraction = false
        respondingInteractionKey = nil
        interactionTask = nil
    }

    /// A resume POST is single-winner and never retried blindly. Transport and
    /// 409 outcomes are reconciled against the exact generation/action fence;
    /// retry is re-enabled only if the server still reports the identical
    /// pending action as authoritative.
    func reconcileAmbiguousInteractionSubmission(
        key: InteractionSubmissionKey,
        submittedInteraction: PendingInteraction,
        operationID: UUID
    ) async {
        do {
            let reconciled = try await repository.reconcile(key.handle)
            guard isCurrentInteractionSubmission(key, operationID: operationID) else { return }
            apply(reconciled)

            if reconciled.state.isTerminal {
                clearInteractionSubmission(key)
                await reloadAfterGeneration()
                guard activeGeneration == key.handle,
                      activeOperationID == operationID else { return }
                finishOperation(operationID)
                return
            }

            if reconciled.pendingInteraction == submittedInteraction,
               reconciled.state == .awaitingApproval(submittedInteraction) {
                if interactionIsExpired(submittedInteraction, at: now()) {
                    isStreaming = false
                    errorMessage = "This question has expired, but the server is still waiting. Check again in a moment or start a new chat."
                    return
                }
                clearInteractionSubmission(key)
                errorMessage = "Your answer did not arrive. Check it and send it again."
                return
            }

            clearInteractionSubmission(key)
            if reconciled.pendingInteraction != nil {
                errorMessage = "The question has changed. Look at it again before you answer."
                return
            }

            isStreaming = true
            do {
                try await repository.resume(key.handle)
                try Task.checkCancellation()
                guard activeGeneration == key.handle,
                      activeOperationID == operationID else { return }
                await consumeSnapshots(
                    handle: key.handle,
                    operationID: operationID,
                    cancellationPolicy: .acknowledgedInteraction
                )
            } catch is CancellationError {
                // Reconciliation proved the action was consumed before this
                // attach. Preserve that proof when attachment is cancelled.
                await handleAcknowledgedInteractionAttachFailure(
                    CancellationError(),
                    handle: key.handle,
                    operationID: operationID
                )
                return
            } catch {
                await handleAcknowledgedInteractionAttachFailure(
                    error,
                    handle: key.handle,
                    operationID: operationID
                )
            }
        } catch is CancellationError {
            return
        } catch {
            guard isCurrentInteractionSubmission(key, operationID: operationID) else { return }
            if error.isUnauthorized {
                clearInteractionSubmission(key)
                await onUnauthorized()
                return
            }
            isStreaming = false
            errorMessage = "It is not clear whether your answer arrived. Tap Resume to check."
        }
    }

    /// The pending action has already been consumed authoritatively. Stream
    /// attachment failures are recoverable, but must never restore the old
    /// approval/question or repeat its POST.
    func handleAcknowledgedInteractionAttachFailure(
        _ error: Error,
        handle: GenerationHandle,
        operationID: UUID
    ) async {
        guard activeGeneration == handle,
              activeOperationID == operationID,
              owns(handle) else { return }
        isStreaming = false
        isStopping = false
        errorMessage = "Your answer was sent, but the connection was lost. Tap Resume to continue."
        if error.isUnauthorized { await onUnauthorized() }
    }
}

/// A streaming delta only grows text payloads: identity, authorship,
/// timing, tree position, and content structure all stay fixed. Anything
/// else (tool calls, files, reorderings) falls back to the full rebuild.
private extension ChatMessage {
    func isStreamingTextGrowth(of previous: ChatMessage) -> Bool {
        guard id == previous.id,
              conversationID == previous.conversationID,
              parentMessageID == previous.parentMessageID,
              author == previous.author,
              createdAt == previous.createdAt,
              model == previous.model,
              endpoint == previous.endpoint,
              content.count == previous.content.count,
              citationAttachments == previous.citationAttachments,
              artifactCatalog == previous.artifactCatalog,
              responseAgents == previous.responseAgents,
              editableTextCatalog == previous.editableTextCatalog
        else { return false }
        for (newPart, oldPart) in zip(content, previous.content) {
            switch (newPart, oldPart) {
            case let (.text(newText), .text(oldText)):
                guard newText.count >= oldText.count else { return false }
            case let (.reasoning(newText), .reasoning(oldText)):
                guard newText.count >= oldText.count else { return false }
            default:
                guard newPart == oldPart else { return false }
            }
        }
        return true
    }
}
