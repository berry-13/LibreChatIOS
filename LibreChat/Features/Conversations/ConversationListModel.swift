import Foundation
import LibreChatDomain
import LibreChatProtocol
import Observation

protocol ConversationListFeatureRepository: ConversationRepository, TargetCatalogRepository, ConversationManagementRepository, ConversationDuplicationRepository {
    func archivedConversations(cursor: String?, limit: Int) async throws -> ConversationPage
    func newChatTargetCatalog() async throws -> TargetCatalogSnapshot
    func rememberRecentChatTargetOptionID(
        _ optionID: String,
        profileID: ServerProfileID,
        accountID: AccountID
    ) async
    /// The options chats were last started with, newest first.
    func recentChatTargetOptionIDs(profileID: ServerProfileID, accountID: AccountID) async -> [String]
    /// Reads one saved composer draft; backs the sidebar's unsent-draft rows.
    func draft(conversationID: ConversationID) async -> String
    // Requirements, not extension-only members: through the existential an
    // extension-only method dispatches statically to the empty default, and
    // the live favorites were never read.
    func chatFavorites() async throws -> [ChatFavorite]
    func replaceChatFavorites(_ favorites: [ChatFavorite]) async throws -> [ChatFavorite]
    func pinnedOrder() async throws -> [String]
    func replacePinnedOrder(_ keys: [String]) async throws -> [String]
    /// Acknowledges the conversation's `lastResponseAt` and caches the result.
    /// Returns false when a newer reply already exists.
    func markConversationSeen(_ conversation: LibreChatDomain.Conversation) async throws -> Bool
    /// Flags the conversation unread, caches it and returns the updated row.
    func markConversationUnread(_ conversation: LibreChatDomain.Conversation) async throws -> LibreChatDomain.Conversation
}

extension ConversationListFeatureRepository {
    func markConversationSeen(_ conversation: LibreChatDomain.Conversation) async throws -> Bool { true }
    func markConversationUnread(
        _ conversation: LibreChatDomain.Conversation
    ) async throws -> LibreChatDomain.Conversation {
        throw LibreChatProtocolError.unsupported("Read state is unavailable.")
    }

    /// Favorites are an optional surface; doubles without live pins read an
    /// empty directory and never mutate.
    func chatFavorites() async throws -> [ChatFavorite] { [] }
    func pinnedOrder() async throws -> [String] { [] }
    func replacePinnedOrder(_ keys: [String]) async throws -> [String] { keys }
    func replaceChatFavorites(_ favorites: [ChatFavorite]) async throws -> [ChatFavorite] { favorites }
    func recentChatTargetOptionIDs(profileID: ServerProfileID, accountID: AccountID) async -> [String] { [] }
    func draft(conversationID: ConversationID) async -> String { "" }
}
extension LibreChatRepository: ConversationListFeatureRepository {}

@MainActor
@Observable
final class ConversationListModel {
    enum State: Equatable {
        case idle
        case loading
        case loaded
        case failed(String)
    }

    private let repository: any ConversationListFeatureRepository
    private let presetRepository: (any PresetRepository)?
    private let presetCreationRepository: (any PresetCreationRepository)?
    private let isOffline: @MainActor () -> Bool
    private let presetsEnabled: @MainActor () -> Bool
    private let onUnauthorized: @MainActor () async -> Void
    /// True when an unsent canvas carries real local content (saved draft
    /// text or in-flight attachments); drives the sidebar's draft rows.
    private let draftCanvasProbe: (@MainActor (ConversationID) async -> Bool)?
    private(set) var state: State = .idle
    private(set) var conversations: [LibreChatDomain.Conversation] = []
    /// The options chats were last started with, newest first.
    private(set) var recentOptionIDs: [ChatTargetOption.ID] = []
    /// Unsent canvases by identity. They are deliberately absent from
    /// `conversations` (no sidebar row until the server assigns one), but
    /// navigation must still resolve them to present the chat page.
    private(set) var unsentCanvases: [ConversationID: LibreChatDomain.Conversation] = [:]
    /// The subset of unsent canvases that hold draft text or attachments.
    /// These render as clearly-local "New Chat" rows: selecting one restores
    /// its composer state, and the row merges into the real conversation the
    /// moment the server assigns an identity.
    private(set) var draftCanvases: [LibreChatDomain.Conversation] = []
    private(set) var nextCursor: String?
    private(set) var isLoadingMore = false
    private(set) var paginationError: String?
    private(set) var freshness: Date?
    private(set) var isShowingCache = false
    private var refreshingRevision: Int?
    var isRefreshing: Bool { refreshingRevision == listingRevision }
    /// Set once a live server refresh lands during loadIfNeeded; the racing
    /// cache read must not overwrite it afterwards.
    private var liveRefreshArrived = false
    /// Distinguishes a failed server refresh from the offline empty placeholder
    /// so cached chats arriving on an offline launch still settle to `.loaded`.
    private var networkRefreshFailed = false
    private var listingRevision = 0
    /// Server-side ids observed across the current pagination traversal; the
    /// final page prunes rows that never appeared.
    private var authoritativeIDs = Set<ConversationID>()
    /// Chats that began here after the last list request left, so its answer
    /// cannot know them.
    private var startedIDs = Set<ConversationID>()
    /// Whole-list favorite replacements run strictly one at a time.
    private var favoritesMutationChain: Task<[ChatFavorite], Error>?
    /// Monotonic sequence for queued replacements; only the newest may
    /// install into the visible list.
    private var favoritesMutationSequence = 0
    /// The last list the server confirmed; optimistic edits roll back to it.
    private var confirmedFavorites: [ChatFavorite] = []
    private var hasLoadedFavorites = false
    private var hasLoadedPinnedOrder = false
    private var targetsLoad: Task<Void, Never>?
    /// Invoked when a draft canvas is discarded so its staged attachments
    /// (and any confirmed remote temp files) are torn down with it.
    var onDiscardUploads: (@MainActor (ConversationID) async -> Void)?
    private(set) var targetCatalog: TargetCatalogSnapshot?
    private(set) var isLoadingTargets = false
    private(set) var targetError: String?
    private(set) var creationError: String?
    private(set) var isCreating = false
    private(set) var activeOperationID: ConversationID?
    /// Never taken out by a listing that lacks it, or the chat would close under
    /// the person reading or writing in it.
    @ObservationIgnored var openConversationID: ConversationID?
    private var acknowledgingIDs: Set<ConversationID> = []
    private var attemptedAcknowledgements: [ConversationID: Date] = [:]
    private var deferredAcknowledgements: [ConversationID: Date] = [:]
    private(set) var duplicationUncertainIDs: Set<ConversationID> = []
    private(set) var favorites: [ChatFavorite] = []
    /// The server's combined pinned-section order (`pinnedOrder` keys).
    private(set) var pinnedOrder: [String] = []
    private var pinnedOrderWrite: Task<[String], Error>?
    private var pinnedOrderRevision = 0
    private(set) var presetLibrary: PresetLibrarySnapshot?
    private(set) var isLoadingPresets = false
    private(set) var presetError: String?
    private(set) var isSavingPreset = false
    private(set) var presetCreationRequiresRefresh = false

    var availableTargets: [ChatTargetOption] { targetCatalog?.options ?? [] }

    /// Pinned targets resolved against the live catalog: favorites whose
    /// model or agent is no longer authorized stay hidden until the catalog
    /// offers them again.
    var favoriteOptions: [ChatTargetOption] {
        let options = availableTargets
        return orderedFavorites.compactMap { favorite in
            switch favorite {
            case let .agent(id):
                return options.first { $0.target.agentID == id }
            case let .spec(name):
                return options.first { $0.target.spec == name }
            case let .model(endpoint, model):
                return options.first {
                    $0.target.endpoint == endpoint && $0.target.model == model
                }
            }
        }
    }

    func isFavorite(_ option: ChatTargetOption) -> Bool {
        favoriteIdentity(of: option).map { favorites.contains($0) } == true
    }
    var availablePresets: [ChatPreset] { presetLibrary?.presets ?? [] }
    var canUsePresets: Bool {
        presetsEnabled() && presetRepository != nil
    }
    var canCreatePresets: Bool {
        canUsePresets
            && presetCreationRepository != nil
            && presetLibrary != nil
            && presetError == nil
            && !presetCreationRequiresRefresh
    }
    var presetLibraryNotices: [String] {
        guard let presetLibrary else { return [] }
        var notices: [String] = []
        for warning in presetLibrary.warnings {
            let notice: String
            switch warning {
            case .invalidPresetCount:
                notice = "Some invalid server presets were hidden."
            case .duplicatePresetID:
                notice = "Duplicate preset identifiers were hidden."
            }
            if !notices.contains(notice) { notices.append(notice) }
        }
        return notices
    }
    var listedConversations: [LibreChatDomain.Conversation] {
        conversations.filter { !$0.isTemporaryConversation }
    }

    /// Favorites in the stored pinned order.
    var orderedFavorites: [ChatFavorite] {
        LibreChatPinnedOrderAPI.ordered(favorites, by: pinnedOrder, key: LibreChatPinnedOrderAPI.key(for:))
    }

    /// Only a project with a visible folder can take a chat out of the flat
    /// list. Pinned chats follow the stored pinned order.
    func sidebarConversations(pinned: Bool, visibleProjects: Set<ProjectID>) -> [LibreChatDomain.Conversation] {
        let listed = listedConversations.filter { conversation in
            guard (conversation.pinned ?? false) == pinned else { return false }
            guard let projectID = conversation.projectID else { return true }
            return !visibleProjects.contains(projectID)
        }
        guard pinned else {
            // An old chat opened from search or a link stands under its own
            // date. One without a date has just been started.
            return listed.enumerated().sorted { first, second in
                let (left, right) = (
                    first.element.updatedAt ?? .distantFuture, second.element.updatedAt ?? .distantFuture
                )
                return left == right ? first.offset < second.offset : left > right
            }.map(\.element)
        }
        return LibreChatPinnedOrderAPI.ordered(listed, by: pinnedOrder) { LibreChatPinnedOrderAPI.key(for: $0.id) }
    }

    var effectiveDefaultTargetID: ChatTargetOption.ID? {
        targetCatalog?.effectiveDefaultOptionID
    }

    var targetCompatibilityNotices: [String] {
        guard let targetCatalog else { return [] }
        var notices: [String] = []
        func appendOnce(_ notice: String) {
            if !notices.contains(notice) { notices.append(notice) }
        }
        for warning in targetCatalog.warnings {
            switch warning {
            case .agentPermissionDenied:
                appendOnce("Agent choices are hidden because this account does not have permission to use them.")
            case .agentDiscoveryUnavailable:
                appendOnce("Agents could not be loaded and are hidden for now.")
            case .unsupportedTargetKind:
                appendOnce("Some models cannot be used in the app yet and are hidden.")
            case .userKeyRequired, .userKeyExpired, .userKeyStatusUnavailable:
                appendOnce("Some providers are hidden because they need a key from you. Add it in Settings.")
            case .invalidModelSpec:
                appendOnce("Some models are not set up correctly on the server and are hidden.")
            }
        }
        return notices
    }

    init(
        repository: any ConversationListFeatureRepository,
        presetRepository: (any PresetRepository)? = nil,
        presetCreationRepository: (any PresetCreationRepository)? = nil,
        isOffline: @escaping @MainActor () -> Bool,
        presetsEnabled: @escaping @MainActor () -> Bool = { false },
        onUnauthorized: @escaping @MainActor () async -> Void,
        draftCanvasProbe: (@MainActor (ConversationID) async -> Bool)? = nil,
        onDiscardUploads: (@MainActor (ConversationID) async -> Void)? = nil
    ) {
        self.repository = repository
        self.presetRepository = presetRepository
        self.presetCreationRepository = presetCreationRepository
        self.isOffline = isOffline
        self.presetsEnabled = presetsEnabled
        self.onUnauthorized = onUnauthorized
        self.draftCanvasProbe = draftCanvasProbe
        self.onDiscardUploads = onDiscardUploads
    }

    /// Recomputes which unsent canvases carry local content and belong in
    /// the sidebar's draft section. Cheap: one draft-store read plus an
    /// in-memory upload probe per canvas.
    func refreshDraftCanvases() async {
        guard let draftCanvasProbe else { return }
        var rows: [LibreChatDomain.Conversation] = []
        for canvas in unsentCanvases.values where !canvas.isTemporaryConversation {
            if await draftCanvasProbe(canvas.id) {
                rows.append(canvas)
            }
        }
        rows.sort {
            ($0.updatedAt ?? .distantPast) > ($1.updatedAt ?? .distantPast)
        }
        if draftCanvases != rows {
            draftCanvases = rows
        }
    }

    /// Discards an unsent draft canvas and clears its saved composer state.
    /// No server request: the conversation does not exist yet.
    func discardDraftCanvas(_ id: ConversationID) async {
        unregisterUnsentCanvas(id)
        await onDiscardUploads?(id)
        if id.isLocalDraft { try? await repository.delete(id: id) }
        await refreshDraftCanvases()
    }

    enum PresetApplicationResolution: Equatable {
        case ready(ChatTargetOption)
        case unsupportedSettings([String])
        case targetUnavailable
        case ambiguousTarget
        case staleOrForeign

        var blockingMessage: String? {
            switch self {
            case .ready:
                nil
            case let .unsupportedSettings(settings):
                "The app cannot use some settings of this preset yet: \(settings.joined(separator: ", "))."
            case .targetUnavailable:
                "You cannot use this preset’s model or agent. Choose another preset."
            case .ambiguousTarget:
                "It is not clear which model this preset means. Choose the model yourself."
            case .staleOrForeign:
                "This preset no longer exists. Choose another one."
            }
        }
    }

    /// `onSaved` runs once the saved chats are there, before the server's.
    func loadIfNeeded(onSaved: @MainActor () -> Void = {}) async {
        guard state == .idle else { return }
        restoreUnsentCanvasManifests()
        // Cache and network read concurrently: the cached page renders as
        // soon as it lands while the server refresh is already in flight.
        liveRefreshArrived = false
        networkRefreshFailed = false
        async let networkRefresh: Void = reload()
        await loadCache()
        onSaved()
        await networkRefresh
    }

    /// What changed on other devices while the app was away. A network that is
    /// not back yet says nothing.
    func refreshOnReturn() async {
        guard state != .idle, state != .loading, refreshingRevision == nil,
              !isLoadingMore, activeOperationID == nil, !isOffline() else { return }
        await reload(quietly: true)
    }

    func reload(quietly: Bool = false) async {
        guard state != .loading || conversations.isEmpty else { return }
        listingRevision &+= 1
        let revision = listingRevision
        let previousState = state
        if conversations.isEmpty, !quietly { state = .loading }
        if isOffline() {
            networkRefreshFailed = false
            state = conversations.isEmpty ? .failed("No cached conversations are available offline.") : .loaded
            return
        }
        refreshingRevision = revision
        defer { if refreshingRevision == revision { refreshingRevision = nil } }
        startedIDs = []
        do {
            let page = try await repository.conversations(cursor: nil, limit: 25)
            guard revision == listingRevision else { return }
            let refreshedIDs = Set(page.conversations.map(\.id))
            let startedMeanwhile = conversations.filter {
                startedIDs.contains($0.id) && !refreshedIDs.contains($0.id)
            }
            liveRefreshArrived = true
            // Seed pagination authority: later pages only add their own ids,
            // so the traversal set must already know the first page's.
            authoritativeIDs = refreshedIDs.union(startedIDs)
            if page.nextCursor == nil {
                // The final page makes the server listing authoritative:
                // conversations deleted or archived by another client must
                // leave the list instead of being preserved by the merge.
                // Temporary chats are never listed.
                let unlisted = conversations.filter {
                    staysUnlisted($0) && !authoritativeIDs.contains($0.id)
                }
                conversations = startedMeanwhile + page.conversations + unlisted
            } else {
                conversations = page.conversations + conversations.filter { !refreshedIDs.contains($0.id) }
            }
            nextCursor = page.nextCursor
            freshness = page.fetchedAt
            isShowingCache = false
            duplicationUncertainIDs.removeAll()
            networkRefreshFailed = false
            state = .loaded
        } catch {
            // A superseded request's 401 must not sign out the session that
            // replaced it.
            guard revision == listingRevision else { return }
            if error is CancellationError {
                if state == .loading { state = previousState == .loading ? .idle : previousState }
                return
            }
            if error.isUnauthorized { await onUnauthorized() }
            guard revision == listingRevision, !quietly else { return }
            // The refresh owns this failure. A successful page or row operation
            // must not dismiss it, and retrying must not clear a row error.
            networkRefreshFailed = true
            state = .failed(error.userFacingMessage)
        }
    }

    private func staysUnlisted(_ conversation: LibreChatDomain.Conversation) -> Bool {
        conversation.id.isLocalDraft || conversation.isTemporaryConversation || conversation.id == openConversationID
    }

    func loadMoreIfNeeded(after conversation: LibreChatDomain.Conversation) async {
        // Temporary chats have no row, so one at the end would never ask for more.
        guard conversation.id == listedConversations.last?.id,
              let nextCursor,
              !isLoadingMore,
              !isOffline() else { return }
        isLoadingMore = true
        defer { isLoadingMore = false }
        // A pagination result only belongs to the listing that produced its
        // cursor; a refresh that lands first invalidates it entirely.
        let revision = listingRevision

        do {
            var cursor = nextCursor
            while true {
                let page = try await repository.conversations(cursor: cursor, limit: 25)
                guard revision == listingRevision, cursor == self.nextCursor else { return }
                for conversation in page.conversations {
                    authoritativeIDs.insert(conversation.id)
                }
                if page.nextCursor == nil {
                    // The traversal completed: rows absent from the accumulated
                    // authoritative listing were deleted or archived elsewhere.
                    conversations = conversations.filter {
                        authoritativeIDs.contains($0.id) || staysUnlisted($0)
                    }
                }
                let existingIDs = Set(conversations.map(\.id))
                let added = page.conversations.filter { !existingIDs.contains($0.id) }
                conversations.append(contentsOf: added)
                self.nextCursor = page.nextCursor
                freshness = page.fetchedAt
                paginationError = nil
                // After a refresh a page can hold only rows already shown. The last
                // row then stays the same and nothing would ask for the next one.
                guard added.isEmpty, let next = page.nextCursor, next != cursor else { break }
                cursor = next
            }
        } catch {
            guard !(error is CancellationError) else { return }
            guard revision == listingRevision else { return }
            if error.isUnauthorized { await onUnauthorized() }
            paginationError = error.userFacingMessage
        }
    }

    func delete(_ conversation: LibreChatDomain.Conversation) async {
        // Admission checks come first: unregistering the canvas manifest
        // before the deletion is admitted would strand its saved draft text.
        guard activeOperationID == nil else { return }
        guard !isOffline() || conversation.id.isLocalDraft else {
            paginationError = "Deleting conversations is unavailable offline."
            return
        }
        activeOperationID = conversation.id
        defer { activeOperationID = nil }
        listingRevision &+= 1
        do {
            try await repository.delete(id: conversation.id)
            // The confirmed DELETE supersedes listings captured before it.
            listingRevision &+= 1
            unregisterUnsentCanvas(conversation.id)
            conversations.removeAll { $0.id == conversation.id }
        } catch {
            if error.isUnauthorized { await onUnauthorized() }
            paginationError = error.userFacingMessage
        }
    }

    func rename(_ conversation: LibreChatDomain.Conversation, title: String) async {
        let normalizedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalizedTitle.isEmpty, activeOperationID == nil, !isOffline() else { return }
        activeOperationID = conversation.id
        defer { activeOperationID = nil }
        listingRevision &+= 1
        do {
            includeConversation(try await repository.rename(id: conversation.id, title: normalizedTitle))
            paginationError = nil
        } catch {
            if error.isUnauthorized { await onUnauthorized() }
            paginationError = error.userFacingMessage
        }
    }

    func setPinned(_ conversation: LibreChatDomain.Conversation, pinned: Bool) async {
        guard activeOperationID == nil, !isOffline() else { return }
        activeOperationID = conversation.id
        defer { activeOperationID = nil }
        listingRevision &+= 1
        do {
            includeConversation(try await repository.pin(id: conversation.id, pinned: pinned))
            paginationError = nil
        } catch {
            if error.isUnauthorized { await onUnauthorized() }
            paginationError = error.userFacingMessage
        }
    }

    /// Acknowledges the reply on screen, as the web does for the open chat.
    /// A stale acknowledgement (a newer reply arrived elsewhere) or a failure
    /// puts the dot back. Each reply gets one attempt, so a rollback cannot
    /// start a retry loop; a newer reply or reopening the chat tries again.
    /// `reply` is the `lastResponseAt` the chat is displaying; only that
    /// reply is acknowledged, never a newer one the sidebar learned of.
    func markSeen(_ id: ConversationID, reply: Date) async {
        if acknowledgingIDs.contains(id) {
            // A newer reply shown while one is in flight is acknowledged
            // when that request finishes.
            deferredAcknowledgements[id] = reply
            return
        }
        guard !isOffline(), !id.isLocalDraft,
              let conversation = conversations.first(where: { $0.id == id }),
              conversation.isUnseen,
              let observed = conversation.lastResponseAt,
              observed == reply,
              attemptedAcknowledgements[id] != observed else { return }
        acknowledgingIDs.insert(id)
        attemptedAcknowledgements[id] = observed
        setLastSeen(observed, for: id, onlyIfResponse: observed)
        // A listing read before the acknowledgement lands must not reinstall
        // the unread row afterwards.
        listingRevision &+= 1
        do {
            if try await repository.markConversationSeen(conversation) {
                listingRevision &+= 1
                // A refresh during the request may have reinstalled the
                // unacknowledged row; the confirmed acknowledgement wins.
                setLastSeen(observed, for: id, onlyIfResponse: observed)
            } else {
                setLastSeen(nil, for: id, onlyIfResponse: observed)
            }
        } catch {
            setLastSeen(nil, for: id, onlyIfResponse: observed)
            if error.isUnauthorized { await onUnauthorized() }
        }
        acknowledgingIDs.remove(id)
        // The attempt map keeps this bounded: the same reply is never retried.
        if let deferred = deferredAcknowledgements.removeValue(forKey: id) {
            await markSeen(id, reply: deferred)
        }
    }

    /// Lets a chat that is opened again retry an acknowledgement that failed.
    func resetAcknowledgementAttempt(for id: ConversationID) {
        attemptedAcknowledgements[id] = nil
    }

    /// True while a seen acknowledgement for the chat is in flight. Marking
    /// it unread waits until then, so the two never cross on the server.
    func isAcknowledging(_ id: ConversationID) -> Bool {
        acknowledgingIDs.contains(id)
    }

    func markUnread(_ conversation: LibreChatDomain.Conversation) async {
        guard activeOperationID == nil, !isOffline(), !isAcknowledging(conversation.id) else { return }
        activeOperationID = conversation.id
        defer { activeOperationID = nil }
        // A listing read before this change must not reinstall the read row.
        listingRevision &+= 1
        do {
            let updated = try await repository.markConversationUnread(conversation)
            if let index = conversations.firstIndex(where: { $0.id == conversation.id }) {
                conversations[index].lastSeenAt = nil
                // A newer reply fetched while the request ran is kept.
                let hasNewerReply = conversations[index].lastResponseAt.map { current in
                    updated.lastResponseAt.map { current > $0 } ?? false
                } ?? false
                if !hasNewerReply {
                    conversations[index].lastResponseAt = updated.lastResponseAt
                    conversations[index].lastResponseMessageID = updated.lastResponseMessageID
                }
            }
            paginationError = nil
        } catch {
            if error.isUnauthorized { await onUnauthorized() }
            paginationError = "Failed to mark conversation as unread"
        }
    }

    /// Writes the local acknowledgement only while the row still shows the
    /// reply it was made for, so a refresh that brought a newer one wins.
    private func setLastSeen(_ date: Date?, for id: ConversationID, onlyIfResponse response: Date?) {
        guard let index = conversations.firstIndex(where: { $0.id == id }),
              conversations[index].lastResponseAt == response else { return }
        conversations[index].lastSeenAt = date
    }

    func archive(_ conversation: LibreChatDomain.Conversation) async {
        guard activeOperationID == nil, !isOffline() else { return }
        activeOperationID = conversation.id
        defer { activeOperationID = nil }
        listingRevision &+= 1
        do {
            _ = try await repository.archive(id: conversation.id, isArchived: true)
            conversations.removeAll { $0.id == conversation.id }
            paginationError = nil
        } catch {
            if error.isUnauthorized { await onUnauthorized() }
            paginationError = error.userFacingMessage
        }
    }

    func duplicate(
        _ conversation: LibreChatDomain.Conversation,
        profileID: ServerProfileID,
        accountID: AccountID
    ) async -> LibreChatDomain.Conversation? {
        guard activeOperationID == nil,
              !isOffline(),
              !conversation.id.isLocalDraft,
              !duplicationUncertainIDs.contains(conversation.id) else { return nil }
        activeOperationID = conversation.id
        defer { activeOperationID = nil }
        listingRevision &+= 1
        do {
            let result = try await repository.duplicate(ConversationDuplicationRequest(
                profileID: profileID,
                accountID: accountID,
                conversationID: conversation.id
            ))
            includeConversation(result.conversation)
            paginationError = nil
            return result.conversation
        } catch {
            if error.isUnauthorized { await onUnauthorized() }
            if error as? ConversationDuplicationError == .ambiguous {
                duplicationUncertainIDs.insert(conversation.id)
            }
            paginationError = error.userFacingMessage
            return nil
        }
    }

    func isDuplicationLocked(_ conversation: LibreChatDomain.Conversation) -> Bool {
        duplicationUncertainIDs.contains(conversation.id)
    }

    func loadTargets(forceRefresh: Bool = false, waitsForPinned: Bool = true) async {
        // Whoever asks while the models load, such as a tap on New Chat, wants
        // them too and waits for the same answer.
        if let targetsLoad { return await targetsLoad.value }
        guard !isOffline() else {
            targetCatalog = nil
            creationError = nil
            targetError = "Models cannot be loaded without a connection."
            return
        }
        if !forceRefresh, targetCatalog != nil { return }
        isLoadingTargets = true
        targetError = nil
        creationError = nil
        // Keep the prior catalog mounted while refreshing: clearing it here
        // made every pill label, avatar, and checkmark collapse to a generic
        // fallback for the length of the round-trip (the "Selected agent"
        // flicker). The stale catalog is presentation state only — creation
        // re-validates the chosen option against this catalog, and a FAILED
        // refresh revokes it below so stale evidence can never enable Create.
        let load = Task { await fetchTargets(waitsForPinned: waitsForPinned) }
        targetsLoad = load
        await load.value
    }

    private func fetchTargets(waitsForPinned: Bool) async {
        defer {
            isLoadingTargets = false
            targetsLoad = nil
        }
        do {
            let catalog = try await repository.newChatTargetCatalog()
            targetCatalog = catalog
            await loadRecentOptions(of: catalog)
            if waitsForPinned { await loadFavorites() } else { Task { await loadFavorites() } }
            // The catalog carries the session identity the manifest
            // namespace is keyed on, so restored canvases attach here.
            restoreUnsentCanvasManifests()
            Task { await refreshDraftCanvases() }
        }
        catch {
            targetCatalog = nil
            if error.isUnauthorized { await onUnauthorized() }
            targetError = error.userFacingMessage
        }
    }

    private func loadRecentOptions(of catalog: TargetCatalogSnapshot) async {
        recentOptionIDs = await repository.recentChatTargetOptionIDs(
            profileID: catalog.profileID,
            accountID: catalog.accountID
        )
    }

    func loadPresets(forceRefresh: Bool = false) async {
        guard !isLoadingPresets else { return }
        guard canUsePresets else {
            presetLibrary = nil
            presetError = nil
            return
        }
        guard !isOffline() else {
            presetLibrary = nil
            presetError = "Presets are unavailable offline."
            return
        }
        if !forceRefresh, presetLibrary != nil { return }
        guard let presetRepository else {
            presetLibrary = nil
            presetError = "Presets are unavailable in this build."
            return
        }
        isLoadingPresets = true
        presetError = nil
        presetLibrary = nil
        defer { isLoadingPresets = false }
        do {
            presetLibrary = try await presetRepository.presets()
            presetCreationRequiresRefresh = false
        } catch {
            if error.isUnauthorized { await onUnauthorized() }
            guard !(error is CancellationError) else { return }
            presetError = error.userFacingMessage
        }
    }

    /// Creates only the small, native-safe preset shape. The selected target
    /// is captured here, then the repository independently re-fetches the
    /// account's live target catalog and compares the exact routing fingerprint
    /// before sending anything to LibreChat.
    func createPreset(
        title: String,
        promptPrefix: String?,
        reviewedTarget: ChatTargetOption,
        parameters: ChatParameters? = nil
    ) async throws -> PresetCreationOutcome {
        guard !isSavingPreset else {
            throw LibreChatProtocolError.unsupported("A preset is already being saved.")
        }
        guard canCreatePresets else {
            throw LibreChatProtocolError.unsupported(
                canUsePresets
                    ? "Refresh saved presets before creating a new one."
                    : "Presets are disabled by this LibreChat server."
            )
        }
        guard !presetCreationRequiresRefresh else {
            throw LibreChatProtocolError.unsupported(
                "Refresh saved presets before attempting another create."
            )
        }
        guard !isOffline() else {
            throw LibreChatProtocolError.unsupported("Presets cannot be saved offline.")
        }
        guard let presetCreationRepository else {
            throw LibreChatProtocolError.unsupported("Preset creation is unavailable in this build.")
        }
        guard let catalog = targetCatalog,
              let currentTarget = catalog.options.first(where: { $0.id == reviewedTarget.id }),
              currentTarget == reviewedTarget else {
            throw PresetCreationError.reviewedTargetChanged
        }

        let request = PresetCreationRequest(
            profileID: catalog.profileID,
            accountID: catalog.accountID,
            presetID: PresetID(rawValue: UUID().uuidString),
            title: title,
            reviewedTarget: try PresetTargetReview(option: currentTarget),
            promptPrefix: promptPrefix,
            parameters: parameters
        )

        isSavingPreset = true
        defer { isSavingPreset = false }
        do {
            let outcome = try await presetCreationRepository.createPreset(request)
            switch outcome {
            case let .confirmed(preset):
                presetCreationRequiresRefresh = false
                // Confirmation proves the owner-scoped preset row, not that
                // its model or agent remains authorized after the mutation.
                // Clear and re-fetch routing evidence before the sheet can
                // select this preset for the pending New Chat.
                await loadTargets(forceRefresh: true)
                installCreatedPreset(
                    preset,
                    profileID: catalog.profileID,
                    accountID: catalog.accountID
                )
            case .outcomeUnknown:
                // The repository already performed the one safe reconciliation
                // read. Force the next user refresh to obtain a new live view;
                // never leave this possibly-created ID looking safe to resubmit.
                presetLibrary = nil
                presetCreationRequiresRefresh = true
            }
            return outcome
        } catch {
            if error.isUnauthorized { await onUnauthorized() }
            throw error
        }
    }

    func presetResolution(_ preset: ChatPreset) -> PresetApplicationResolution {
        guard let presetLibrary,
              let targetCatalog,
              presetLibrary.profileID == targetCatalog.profileID,
              presetLibrary.accountID == targetCatalog.accountID,
              let currentPreset = presetLibrary.presets.first(where: { $0.id == preset.id }),
              currentPreset == preset else {
            return .staleOrForeign
        }
        guard preset.unsupportedSettings.isEmpty else {
            return .unsupportedSettings(preset.unsupportedSettings)
        }
        guard let presetTarget = preset.target else { return .targetUnavailable }

        let matches = targetCatalog.options.filter { option in
            Self.matchesPresetTarget(presetTarget, authorizedTarget: option.target)
        }
        if matches.count == 1, let match = matches.first { return .ready(match) }
        return matches.isEmpty ? .targetUnavailable : .ambiguousTarget
    }

    func createConversation(
        title: String,
        preset: ChatPreset,
        isTemporary: Bool = false
    ) async -> LibreChatDomain.Conversation? {
        guard !isCreating else { return nil }
        guard !isOffline() else {
            creationError = "New chats are unavailable offline."
            return nil
        }
        creationError = nil
        guard case let .ready(option) = presetResolution(preset),
              let presetTarget = preset.target else {
            creationError = presetResolution(preset).blockingMessage
                ?? "This preset cannot be used. Choose another one."
            return nil
        }

        var executionTarget = option.target
        if let promptPrefix = presetTarget.promptPrefix {
            executionTarget.promptPrefix = promptPrefix
        }
        return await createUnsentCanvas(
            title: title,
            target: executionTarget,
            parameters: preset.parameters,
            rememberOptionID: option.id,
            isTemporary: isTemporary
        )
    }

    func createConversation(
        title: String,
        target: ChatTargetOption,
        projectID: ProjectID? = nil,
        isTemporary: Bool = false
    ) async -> LibreChatDomain.Conversation? {
        guard !isCreating else { return nil }
        guard !isOffline() else {
            creationError = "New chats are unavailable offline."
            return nil
        }
        creationError = nil
        guard let currentCatalog = targetCatalog,
              let currentTarget = currentCatalog.options.first(where: { $0.id == target.id }),
              currentTarget == target else {
            let message = "That model or agent is no longer available. Refresh and choose again."
            targetError = message
            creationError = message
            return nil
        }
        return await createUnsentCanvas(
            title: title,
            target: currentTarget.target,
            rememberOptionID: currentTarget.id,
            projectID: projectID,
            isTemporary: isTemporary
        )
    }

    /// LibreChat's contract: a new chat is not a conversation until the server
    /// assigns one. The unsent canvas returned here is ephemeral UI state —
    /// it never inserts a sidebar row. The server's start receipt supplies the
    /// real conversation identity, and `replaceConversation` inserts that row
    /// at the moment of assignment.
    private func createUnsentCanvas(
        title: String,
        target: ConversationTarget,
        parameters: ChatParameters? = nil,
        rememberOptionID: ChatTargetOption.ID,
        projectID: ProjectID? = nil,
        isTemporary: Bool = false
    ) async -> LibreChatDomain.Conversation? {
        isCreating = true
        defer { isCreating = false }
        do {
            var canvas = try await repository.createConversation(
                title: title,
                target: target,
                isTemporary: isTemporary
            )
            canvas.projectID = projectID
            canvas.savedParameters = parameters
            registerUnsentCanvas(canvas)
            if canvas.id.isLocalDraft, let catalog = targetCatalog {
                await repository.rememberRecentChatTargetOptionID(
                    rememberOptionID,
                    profileID: catalog.profileID,
                    accountID: catalog.accountID
                )
                await loadRecentOptions(of: catalog)
            }
            return canvas
        } catch {
            if error.isUnauthorized { await onUnauthorized() }
            creationError = error.userFacingMessage
            return nil
        }
    }

    func replaceConversation(
        id: ConversationID,
        with conversation: LibreChatDomain.Conversation
    ) {
        unregisterUnsentCanvas(id)
        if !conversations.contains(where: { $0.id == conversation.id }) { noteStarted(conversation.id) }
        conversations.removeAll { $0.id == conversation.id && $0.id != id }
        if let index = conversations.firstIndex(where: { $0.id == id }) {
            conversations[index] = conversation
        } else {
            conversations.insert(conversation, at: 0)
        }
        Task { await refreshDraftCanvases() }
    }

    func includeConversation(_ conversation: LibreChatDomain.Conversation) {
        if let index = conversations.firstIndex(where: { $0.id == conversation.id }) {
            conversations[index] = conversation
        } else {
            noteStarted(conversation.id)
            conversations.insert(conversation, at: 0)
        }
    }

    private func noteStarted(_ id: ConversationID) {
        startedIDs.insert(id)
        authoritativeIDs.insert(id)
    }

    private func loadFavorites() async {
        guard !isOffline() else { return }
        let sequence = favoritesMutationSequence
        await loadPinnedOrder()
        do {
            let loaded = try await repository.chatFavorites()
            // A pin made meanwhile owns the list now.
            guard sequence == favoritesMutationSequence else { return }
            favorites = loaded
            confirmedFavorites = loaded
            hasLoadedFavorites = true
        } catch is CancellationError {
        } catch {
            if error.isUnauthorized { await onUnauthorized() }
            guard sequence == favoritesMutationSequence else { return }
            favorites = []
            confirmedFavorites = []
            hasLoadedFavorites = false
        }
    }

    private func loadPinnedOrder() async {
        guard pinnedOrderWrite == nil else { return }
        let revision = pinnedOrderRevision
        do {
            let loaded = try await repository.pinnedOrder()
            // A reorder that started meanwhile owns the order now.
            guard revision == pinnedOrderRevision else { return }
            pinnedOrder = loaded
            hasLoadedPinnedOrder = true
        } catch is CancellationError {
        } catch {
            if error.isUnauthorized { await onUnauthorized() }
            // Without a stored order the pinned items keep their natural order.
        }
    }

    /// Moves pinned chats within the Pinned section and stores the combined
    /// order (favorites first, then chats, as the web keeps the kinds
    /// grouped). A failure restores the previous order.
    func movePinnedConversations(
        _ visible: [LibreChatDomain.Conversation],
        from source: IndexSet,
        to destination: Int
    ) async {
        guard !isOffline(), pinnedOrderWrite == nil else { return }
        // The whole order is replaced, so the saved one has to be known first.
        if !hasLoadedPinnedOrder { await loadPinnedOrder() }
        guard hasLoadedPinnedOrder, pinnedOrderWrite == nil else {
            paginationError = "The pinned order could not be saved."
            return
        }
        var moved = visible
        moved.move(fromOffsets: source, toOffset: destination)
        let previous = pinnedOrder
        let keys = LibreChatPinnedOrderAPI.merging(
            moved.map { LibreChatPinnedOrderAPI.key(for: $0.id) },
            into: pinnedOrder,
            displayed: orderedFavorites.map(LibreChatPinnedOrderAPI.key(for:))
                + visible.map { LibreChatPinnedOrderAPI.key(for: $0.id) }
        )
        pinnedOrderRevision &+= 1
        pinnedOrder = keys
        let repository = self.repository
        let write = Task { try await repository.replacePinnedOrder(keys) }
        pinnedOrderWrite = write
        defer { pinnedOrderWrite = nil }
        do {
            pinnedOrder = try await write.value
        } catch {
            pinnedOrder = previous
            if error.isUnauthorized { await onUnauthorized() }
            paginationError = "The pinned order could not be saved."
        }
    }

    /// Optimistically pins/unpins a target, then replaces the whole server
    /// list once; failures roll the optimistic change back.
    func toggleFavorite(_ option: ChatTargetOption) async {
        guard let identity = favoriteIdentity(of: option) else { return }
        // A change replaces the whole list on the server, so the pins already
        // there have to be known first.
        let isPinning = !favorites.contains(identity)
        if !hasLoadedFavorites { await loadFavorites() }
        guard hasLoadedFavorites else {
            reportOperationError("Pinned models could not be loaded. Try again.")
            return
        }
        // Already as asked for, it only did not show yet.
        guard favorites.contains(identity) != isPinning else { return }
        // Each queued replacement is based on the current optimistic list so
        // pending edits are never dropped; a chain failure rolls everything
        // back to the last confirmed list.
        let previous = favorites
        var updated = previous
        if let index = updated.firstIndex(of: identity) {
            updated.remove(at: index)
        } else {
            guard updated.count < LibreChatFavoritesAPI.maximumCount else {
                reportOperationError(
                    "LibreChat allows at most \(LibreChatFavoritesAPI.maximumCount) pinned models and agents."
                )
                return
            }
            updated.append(identity)
        }
        favorites = updated
        // Whole-list replacements are serialized: two overlapping POSTs can
        // apply out of order on the server and resurrect a removed chip.
        let previousChain = favoritesMutationChain
        let repository = self.repository
        let replacement = Task<[ChatFavorite], Error> {
            _ = try? await previousChain?.value
            return try await repository.replaceChatFavorites(updated)
        }
        favoritesMutationSequence &+= 1
        let sequence = favoritesMutationSequence
        favoritesMutationChain = replacement
        do {
            let confirmed = try await replacement.value
            // The response is always the new rollback baseline, but only the
            // newest queued write may install into the visible list — an
            // older completion would drop a later toggle.
            confirmedFavorites = confirmed
            if sequence == favoritesMutationSequence {
                favorites = confirmed
            }
        } catch is CancellationError {
        } catch {
            if error.isUnauthorized { await onUnauthorized() }
            // Post-dispatch failure is ambiguous: the write may have
            // committed. Reconcile server truth instead of rolling back.
            if let authoritative = try? await repository.chatFavorites() {
                // Only the newest mutation sequence may install
                // reconciliation results: an older delayed GET must not
                // overwrite a newer toggle's confirmed response or corrupt
                // the rollback baseline.
                guard sequence == favoritesMutationSequence else { return }
                confirmedFavorites = authoritative
                favorites = authoritative
                reportOperationError("Pinned model state was re-checked against LibreChat after a save failure.")
            } else if sequence == favoritesMutationSequence {
                favorites = confirmedFavorites
                reportOperationError(error.userFacingMessage)
            }
        }
    }

    private func favoriteIdentity(of option: ChatTargetOption) -> ChatFavorite? {
        if let agentID = option.target.agentID, !agentID.isEmpty {
            return .agent(id: agentID)
        }
        if let spec = option.target.spec, !spec.isEmpty {
            return .spec(name: spec)
        }
        let endpoint = option.target.endpoint
        guard let model = option.target.model,
              !endpoint.isEmpty, !model.isEmpty else { return nil }
        return .model(endpoint: endpoint, model: model)
    }

    /// Resolves a conversation by id across persisted rows and live unsent
    /// canvases, so navigation can present a brand-new chat immediately.
    func conversation(withID id: ConversationID) -> LibreChatDomain.Conversation? {
        if let conversation = conversations.first(where: { $0.id == id }) {
            return conversation
        }
        return unsentCanvases[id]
    }

    @ObservationIgnored private var restoredScope: (profileID: ServerProfileID, accountID: AccountID)?

    /// The catalog identity scopes the durable manifest namespace; canvases
    /// created before the catalog is known stay session-only.
    private var unsentManifestScope: (profileID: ServerProfileID, accountID: AccountID)? {
        guard let catalog = targetCatalog else { return restoredScope }
        return (catalog.profileID, catalog.accountID)
    }

    func registerUnsentCanvas(_ canvas: LibreChatDomain.Conversation) {
        unsentCanvases[canvas.id] = canvas
        if canvas.id.isLocalDraft, !canvas.isTemporaryConversation,
           let scope = unsentManifestScope {
            UnsentCanvasManifestStore.save(
                canvas,
                profileID: scope.profileID.rawValue,
                accountID: scope.accountID.rawValue
            )
        }
        Task { await refreshDraftCanvases() }
    }

    func unregisterUnsentCanvas(_ id: ConversationID) {
        unsentCanvases.removeValue(forKey: id)
        if let scope = unsentManifestScope {
            UnsentCanvasManifestStore.remove(
                id,
                profileID: scope.profileID.rawValue,
                accountID: scope.accountID.rawValue
            )
        }
    }

    /// Restores persisted canvases at launch; refreshDraftCanvases later
    /// surfaces only those whose saved draft text still exists in this
    /// profile's scope.
    private func restoreUnsentCanvasManifests() {
        guard let scope = unsentManifestScope else { return }
        restoreUnsentCanvases(profileID: scope.profileID, accountID: scope.accountID)
    }

    /// Also before the models are loaded, or without a connection.
    func restoreUnsentCanvases(profileID: ServerProfileID, accountID: AccountID) {
        restoredScope = (profileID, accountID)
        for canvas in UnsentCanvasManifestStore.restoreAll(
            profileID: profileID.rawValue,
            accountID: accountID.rawValue
        ) where unsentCanvases[canvas.id] == nil {
            unsentCanvases[canvas.id] = canvas
        }
    }

    /// Surfaces a failed row-level operation (inline menu actions) on the
    /// list's existing transient error banner.
    func reportOperationError(_ message: String?) {
        paginationError = message
    }

    private func loadCache() async {
        do {
            guard let page = try await repository.cachedConversations(limit: 25) else { return }
            // A live refresh that completed while this cache read was in
            // flight wins; writing the stale page over it would leave the
            // list cache-backed until the next manual reload.
            guard !liveRefreshArrived, !page.conversations.isEmpty else { return }
            let cachedIDs = Set(page.conversations.map(\.id))
            conversations = conversations.filter {
                startedIDs.contains($0.id) && !cachedIDs.contains($0.id)
            } + page.conversations
            freshness = page.fetchedAt
            isShowingCache = true
            // An online refresh may already have failed while the cache was loading.
            if case .failed = state, networkRefreshFailed { return }
            state = .loaded
        } catch {
            AppLog.persistence.error("Conversation cache read failed.")
        }
    }

    private static func matchesPresetTarget(
        _ preset: ConversationTarget,
        authorizedTarget: ConversationTarget
    ) -> Bool {
        guard preset.endpoint == authorizedTarget.endpoint else { return false }
        let coordinates: [(String?, String?)] = [
            (preset.endpointType, authorizedTarget.endpointType),
            (preset.model, authorizedTarget.model),
            (preset.agentID, authorizedTarget.agentID),
            (preset.assistantID, authorizedTarget.assistantID),
            (preset.spec, authorizedTarget.spec)
        ]
        return coordinates.allSatisfy { required, actual in
            guard let required else { return true }
            return required == actual
        }
    }

    private func installCreatedPreset(
        _ preset: ChatPreset,
        profileID: ServerProfileID,
        accountID: AccountID
    ) {
        var snapshot = presetLibrary.flatMap {
            $0.profileID == profileID && $0.accountID == accountID ? $0 : nil
        } ?? PresetLibrarySnapshot(
            profileID: profileID,
            accountID: accountID,
            presets: []
        )
        snapshot.presets.removeAll { $0.id == preset.id }
        snapshot.presets.insert(preset, at: 0)
        snapshot.fetchedAt = Date()
        presetLibrary = snapshot
        presetError = nil
    }
}

@MainActor
@Observable
final class ArchivedConversationListModel {
    enum State: Equatable {
        case idle
        case loading
        case loaded
        case failed(String)
    }

    private let repository: any ConversationListFeatureRepository
    private let onUnauthorized: @MainActor () async -> Void
    private(set) var state: State = .idle
    private(set) var conversations: [LibreChatDomain.Conversation] = []
    private(set) var nextCursor: String?
    private(set) var isLoadingMore = false
    private(set) var operationID: ConversationID?
    private(set) var errorMessage: String?

    init(
        repository: any ConversationListFeatureRepository,
        onUnauthorized: @escaping @MainActor () async -> Void
    ) {
        self.repository = repository
        self.onUnauthorized = onUnauthorized
    }

    func loadIfNeeded() async {
        guard state == .idle else { return }
        await reload()
    }

    /// Mutations (unarchive, delete) advance this so an in-flight listing
    /// that captured pre-mutation state can never resurrect a removed row.
    private var listingRevision = 0

    func reload() async {
        guard operationID == nil else { return }
        if conversations.isEmpty { state = .loading }
        errorMessage = nil
        listingRevision &+= 1
        let revision = listingRevision
        do {
            let page = try await repository.archivedConversations(cursor: nil, limit: 25)
            guard revision == listingRevision else { return }
            conversations = page.conversations
            nextCursor = page.nextCursor
            state = .loaded
        } catch {
            guard revision == listingRevision else { return }
            if error.isUnauthorized { await onUnauthorized() }
            state = conversations.isEmpty ? .failed(error.userFacingMessage) : .loaded
            errorMessage = conversations.isEmpty ? nil : error.userFacingMessage
        }
    }

    func loadMoreIfNeeded(after conversation: LibreChatDomain.Conversation) async {
        guard conversation.id == conversations.last?.id,
              let nextCursor,
              !isLoadingMore else { return }
        isLoadingMore = true
        defer { isLoadingMore = false }
        let revision = listingRevision
        do {
            let page = try await repository.archivedConversations(cursor: nextCursor, limit: 25)
            guard revision == listingRevision else { return }
            let existingIDs = Set(conversations.map(\.id))
            conversations.append(contentsOf: page.conversations.filter { !existingIDs.contains($0.id) })
            self.nextCursor = page.nextCursor
        } catch {
            guard revision == listingRevision else { return }
            if error.isUnauthorized { await onUnauthorized() }
            errorMessage = error.userFacingMessage
        }
    }

    func unarchive(_ conversation: LibreChatDomain.Conversation) async -> LibreChatDomain.Conversation? {
        guard operationID == nil else { return nil }
        operationID = conversation.id
        defer { operationID = nil }
        listingRevision &+= 1
        do {
            let restored = try await repository.archive(id: conversation.id, isArchived: false)
            conversations.removeAll { $0.id == conversation.id }
            errorMessage = nil
            return restored
        } catch {
            if error.isUnauthorized { await onUnauthorized() }
            errorMessage = error.userFacingMessage
            return nil
        }
    }

    func delete(_ conversation: LibreChatDomain.Conversation) async {
        guard operationID == nil else { return }
        operationID = conversation.id
        defer { operationID = nil }
        listingRevision &+= 1
        do {
            try await repository.delete(id: conversation.id)
            conversations.removeAll { $0.id == conversation.id }
            errorMessage = nil
        } catch {
            if error.isUnauthorized { await onUnauthorized() }
            errorMessage = error.userFacingMessage
        }
    }
}


/// Durable metadata for unsent draft canvases. The draft text lives in
/// SwiftData, but the canvas (its local id, target, and project) previously
/// existed only in memory, so a process termination between typing and the
/// first send made the saved text permanently unreachable.
enum UnsentCanvasManifestStore {
    /// Manifests carry private targets and prompts, so they live in
    /// per-profile/account namespaces that are excluded from backups and
    /// deleted with their owning account's local data.
    static func directory(profileID: String, accountID: String) -> URL {
        let namespace = String(
            (profileID + "." + accountID).map {
                $0.isLetter || $0.isNumber ? $0 : "_"
            }
        )
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appending(path: "LibreChatUnsentCanvases", directoryHint: .isDirectory)
            .appending(path: namespace, directoryHint: .isDirectory)
    }

    static func url(for id: ConversationID, profileID: String, accountID: String) -> URL {
        let safe = String(id.rawValue.map {
            $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" ? $0 : "_"
        })
        return directory(profileID: profileID, accountID: accountID)
            .appending(path: safe + ".json")
    }

    static func save(
        _ canvas: LibreChatDomain.Conversation,
        profileID: String,
        accountID: String
    ) {
        do {
            let directory = directory(profileID: profileID, accountID: accountID)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            excludeFromBackups(directory)
            let fileURL = url(for: canvas.id, profileID: profileID, accountID: accountID)
            let data = try JSONEncoder().encode(canvas)
            try data.write(to: fileURL, options: .atomic)
            excludeFromBackups(fileURL)
        } catch {
            AppLog.persistence.error("Unsent canvas metadata could not be persisted.")
        }
    }

    static func remove(_ id: ConversationID, profileID: String, accountID: String) {
        try? FileManager.default.removeItem(
            at: url(for: id, profileID: profileID, accountID: accountID)
        )
    }

    static func removeAll(profileID: String, accountID: String) {
        try? FileManager.default.removeItem(
            at: directory(profileID: profileID, accountID: accountID)
        )
    }

    /// Removes every account namespace under this profile.
    static func removeAllForProfile(_ profileID: ServerProfileID) {
        let prefix = String(profileID.rawValue.map {
            $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" ? $0 : "_"
        }) + "_"
        let root = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appending(path: "LibreChatUnsentCanvases", directoryHint: .isDirectory)
        let namespaceDirs = (try? FileManager.default.contentsOfDirectory(
            at: root,
            includingPropertiesForKeys: [.isDirectoryKey]
        )) ?? []
        for dirURL in namespaceDirs where dirURL.lastPathComponent.hasPrefix(prefix) {
            try? FileManager.default.removeItem(at: dirURL)
        }
    }

    static func restoreAll(profileID: String, accountID: String) -> [LibreChatDomain.Conversation] {
        let directory = directory(profileID: profileID, accountID: accountID)
        let urls = (try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: nil
        )) ?? []
        return urls.compactMap { fileURL in
            guard fileURL.pathExtension == "json" else { return nil }
            return try? JSONDecoder().decode(LibreChatDomain.Conversation.self, from: Data(contentsOf: fileURL))
        }
    }

    private static func excludeFromBackups(_ url: URL) {
        var mutableURL = url
        var resourceValues = URLResourceValues()
        resourceValues.isExcludedFromBackup = true
        try? mutableURL.setResourceValues(resourceValues)
    }
}