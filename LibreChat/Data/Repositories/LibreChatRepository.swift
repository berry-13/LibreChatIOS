import Foundation
import LibreChatDomain
import LibreChatProtocol
import OSLog

actor LibreChatRepository: AccountAccessRepository, AccountProfileRepository, ConversationRepository, ConversationForkRepository, ConversationDuplicationRepository, TargetCatalogRepository, UserKeyRepository, AgentRepository, AgentManagementRepository, BasicAgentCreationRepository, SkillRepository, MCPRepository, MemoryRepository, PromptRepository, PromptManagementRepository, PresetRepository, PresetCreationRepository, FileLibraryRepository, ConversationManagementRepository, ConversationTagRepository, ProjectRepository, SharedLinkRepository, SharedSnapshotRepository, ChatRepository, ChatFollowUpRepository, RecoverableSteerRepository, RecoverableSteerDiscardRepository, GenerationSteeringRepository, MessageEditingRepository, MessageFeedbackRepository, ArtifactRepository, GeneratedFileRepository, SpeechTranscriptionRepository, SpeechSynthesisRepository {
    static let generationProtocolVersion = 2
    static let generationProtocolHeader = "X-LibreChat-Generation-Protocol"
    static let noParentMessageID = "00000000-0000-0000-0000-000000000000"

    var profile: ServerProfile
    var accountID: AccountID?
    var activeUserRole: String?
    var activeUserProvider: String?
    let runtime: LibreChatRuntime
    let cache: CacheCoordinator
    let generationSession: GenerationSession
    let fileTransfer: FileTransferManager
    var fileDeletionIDs: Set<String> = []
    let generationStartSleep: @Sendable (Duration) async throws -> Void
    let generationDecoder = LibreChatGenerationDecoder()
    var initialResume: [GenerationHandle: Bool] = [:]
    var lastCheckpoint: [GenerationHandle: Date] = [:]
    var latestSnapshots: [GenerationHandle: GenerationSnapshot] = [:]
    var activeStreamTasks: [GenerationHandle: Task<Void, Never>] = [:]
    var steeringControlLanes: [GenerationHandle: SteeringControlLane] = [:]
    var fileTransferEpoch: UInt64 = 0
    /// Nothing is sent between a sign-out and the next activated account.
    var isSignedOut = false
    /// A chat still open while it is deleted must not save its draft again.
    var deletedConversationIDs: Set<ConversationID> = []
    var scheduleDiscovery = UUID()
    var setupContext: EventContext?
    var setupMutation: UUID?
    var channelMutation: UUID?
    var eventContext: EventContext?
    var scheduleContext: ScheduleContext?
    var reviewMutation: UUID?
    var scheduleMutation: UUID?
    var startupConfiguration: StartupConfigDTO?
    var conversationSynchronizationIDs: Set<ConversationID>?
    var nextConversationSynchronizationCursor: String?
    var conversationSynchronizationStartedAt = Date.distantPast
    var memoryCharacterLimit: Int?
    var temporaryConversationIDs: Set<ConversationID> = []
    var promptMutationID: UUID?
    var presetMutationID: UUID?
    var basicAgentCreationID: UUID?
    var agentMutationIDs: [AgentID: UUID] = [:]
    var skillActivationMutationID: UUID?

    init(
        profile: ServerProfile,
        runtime: LibreChatRuntime,
        cache: CacheCoordinator,
        eventStreamTransport: (any EventStreamTransport)? = nil,
        generationStartSleep: @escaping @Sendable (Duration) async throws -> Void = {
            try await Task.sleep(for: $0)
        }
    ) {
        self.profile = profile
        accountID = profile.accountIdentifier
        self.runtime = runtime
        self.cache = cache
        self.generationStartSleep = generationStartSleep
        generationSession = GenerationSession(
            transport: eventStreamTransport ?? URLSessionEventStreamTransport(
                observability: AppLog.protocolObservability
            )
        )
        fileTransfer = FileTransferManager(runtime: runtime)
    }

    func activate(account: UserAccount) {
        accountID = account.id
        isSignedOut = false
        activeUserRole = account.role
        activeUserProvider = account.provider
        startupConfiguration = nil
        scheduleDiscovery = UUID()
        setupContext = nil
        setupMutation = nil
        eventContext = nil
        scheduleContext = nil
        reviewMutation = nil
        scheduleMutation = nil
        profile.accountIdentifier = account.id
        conversationSynchronizationIDs = nil
        nextConversationSynchronizationCursor = nil
        memoryCharacterLimit = nil
        temporaryConversationIDs.removeAll()
        promptMutationID = nil
        presetMutationID = nil
        basicAgentCreationID = nil
        agentMutationIDs.removeAll()
        skillActivationMutationID = nil
    }

    func update(profile: ServerProfile) {
        let namespaceChanged = self.profile.id != profile.id
            || accountID != profile.accountIdentifier
        self.profile = profile
        accountID = profile.accountIdentifier
        if namespaceChanged {
            activeUserProvider = nil
            startupConfiguration = nil
            scheduleDiscovery = UUID()
            setupContext = nil
            setupMutation = nil
            eventContext = nil
            scheduleContext = nil
            reviewMutation = nil
            scheduleMutation = nil
            temporaryConversationIDs.removeAll()
            promptMutationID = nil
            presetMutationID = nil
            basicAgentCreationID = nil
            agentMutationIDs.removeAll()
            skillActivationMutationID = nil
        }
    }

    func currentCapabilities() -> ServerCapabilities? { profile.capabilities }

    func activeAccountID() throws -> AccountID {
        guard let accountID else { throw LibreChatProtocolError.unauthorized }
        return accountID
    }

    func resolvedMemoryCharacterLimit() async throws -> Int {
        if let memoryCharacterLimit { return memoryCharacterLimit }
        return try await memories().characterLimit
    }

    func followUpNamespace(
        conversationID: ConversationID
    ) throws -> FollowUpQueueNamespace {
        try FollowUpQueueNamespace(
            profileID: profile.id,
            accountID: activeAccountID(),
            conversationID: conversationID
        )
    }
}
