import LibreChatDomain
import LibreChatProtocol
import SwiftData
import XCTest
@testable import LibreChat

extension ArchitectureTests {
    func testFailedRefreshKeepsChatsAndRetryLeavesRowErrorsAlone() async {
        let saved = Conversation(id: .init(rawValue: "saved"), title: "Saved")
        let updated = Conversation(id: saved.id, title: "Updated")
        let repository = ConversationListRepositoryDouble(pages: [
            ConversationPage(conversations: []), ConversationPage(conversations: [updated])
        ])
        let model = ConversationListModel(repository: repository, isOffline: { false }, onUnauthorized: {})
        model.includeConversation(saved)
        await repository.whileAListIsOnItsWay { throw URLError(.notConnectedToInternet) }

        await model.reload()

        guard case .failed = model.state else { return XCTFail("Expected a refresh failure") }
        XCTAssertFalse(model.isRefreshing)
        XCTAssertEqual(model.conversations, [saved])
        XCTAssertNil(model.paginationError)
        model.reportOperationError("Could not rename this chat.")
        await model.reload()
        XCTAssertEqual(model.state, .loaded)
        XCTAssertEqual(model.conversations, [updated])
        XCTAssertEqual(model.paginationError, "Could not rename this chat.")
    }

    func testLateRefreshFailureDoesNotReplaceNewerSuccess() async {
        let fresh = Conversation(id: .init(rawValue: "fresh"), title: "Fresh")
        let repository = ConversationListRepositoryDouble(pages: [
            ConversationPage(conversations: []), ConversationPage(conversations: [fresh])
        ])
        let model = ConversationListModel(repository: repository, isOffline: { false }, onUnauthorized: {})
        await repository.whileAListIsOnItsWay {
            await model.reload()
            throw URLError(.timedOut)
        }

        await model.reload()

        XCTAssertEqual(model.state, .loaded)
        XCTAssertEqual(model.conversations, [fresh])
        XCTAssertFalse(model.isRefreshing)
    }

    func testLoadCacheSettlesOfflineLaunchAndPreservesOnlineRefreshFailure() async {
        let saved = Conversation(id: .init(rawValue: "saved"), title: "Saved")
        let connectivity = MutableOfflineState()
        connectivity.value = true
        let offlineRepo = ConversationListRepositoryDouble(
            pages: [],
            cachedPage: ConversationPage(conversations: [saved])
        )
        let offlineModel = ConversationListModel(
            repository: offlineRepo,
            isOffline: { connectivity.value },
            onUnauthorized: {}
        )
        await offlineRepo.whileCacheIsOnItsWay {
            // Wait for the concurrent offline reload() to mark empty-offline
            // failure, then flip connectivity before the cache page resolves.
            for _ in 0..<100 {
                let failed = await MainActor.run {
                    if case .failed = offlineModel.state { return true }
                    return false
                }
                if failed { break }
                try? await Task.sleep(for: .milliseconds(5))
            }
            await MainActor.run { connectivity.value = false }
        }

        await offlineModel.loadIfNeeded()

        XCTAssertEqual(offlineModel.state, .loaded)
        XCTAssertEqual(offlineModel.conversations, [saved])
        XCTAssertTrue(offlineModel.isShowingCache)

        // Contrast with an online refresh failure while the cache is loading:
        // the failed-refresh state must remain so Retry stays visible.
        let onlineRepo = ConversationListRepositoryDouble(
            pages: [ConversationPage(conversations: [])],
            cachedPage: ConversationPage(conversations: [saved])
        )
        let onlineModel = ConversationListModel(
            repository: onlineRepo,
            isOffline: { false },
            onUnauthorized: {}
        )
        await onlineRepo.whileAListIsOnItsWay { throw URLError(.cannotConnectToHost) }
        await onlineRepo.whileCacheIsOnItsWay {
            for _ in 0..<100 {
                let failed = await MainActor.run {
                    if case .failed = onlineModel.state { return true }
                    return false
                }
                if failed { break }
                try? await Task.sleep(for: .milliseconds(5))
            }
        }

        await onlineModel.loadIfNeeded()

        guard case .failed = onlineModel.state else {
            return XCTFail("Expected online refresh failure to survive cache load")
        }
        XCTAssertEqual(onlineModel.conversations, [saved])
        XCTAssertTrue(onlineModel.isShowingCache)
    }

    func testChatsReturnToTheirSidebarSectionsWhenTheirProjectIsUnavailable() {
        let projectID = ProjectID(rawValue: "project")
        let pinned = Conversation(id: .init(rawValue: "pin"), title: "Pin", pinned: true, projectID: projectID)
        let dated = Conversation(id: .init(rawValue: "chat"), title: "Chat", projectID: projectID)
        let model = ConversationListModel(
            repository: ConversationListRepositoryDouble(pages: []),
            isOffline: { false },
            onUnauthorized: {}
        )
        model.includeConversation(pinned)
        model.includeConversation(dated)

        XCTAssertTrue(model.sidebarConversations(pinned: true, visibleProjects: [projectID]).isEmpty)
        XCTAssertEqual(model.sidebarConversations(pinned: true, visibleProjects: []), [pinned])
        XCTAssertEqual(model.sidebarConversations(pinned: false, visibleProjects: []), [dated])
    }

    func testOldChatOpenedFromSearchStandsUnderItsOwnDate() {
        func chat(_ id: String, _ time: TimeInterval?) -> Conversation {
            Conversation(id: .init(rawValue: id), title: id, updatedAt: time.map(Date.init(timeIntervalSince1970:)))
        }
        let model = ConversationListModel(
            repository: ConversationListRepositoryDouble(pages: []), isOffline: { false }, onUnauthorized: {}
        )
        for conversation in [chat("recent", 3_000), chat("newest", 4_000), chat("old", 1_000), chat("started", nil)] {
            model.includeConversation(conversation)
        }

        XCTAssertEqual(
            model.sidebarConversations(pinned: false, visibleProjects: []).map(\.id.rawValue),
            ["started", "newest", "recent", "old"]
        )
    }

    func testConversationListPartialRefreshKeepsAlreadyLoadedOlderChats() async {
        let older = Conversation(id: ConversationID(rawValue: "older"), title: "Older")
        let first = Conversation(id: ConversationID(rawValue: "first"), title: "First")
        let updatedFirst = Conversation(id: first.id, title: "First updated")
        let repository = ConversationListRepositoryDouble(pages: [
            ConversationPage(conversations: [first, older], nextCursor: nil),
            ConversationPage(conversations: [updatedFirst], nextCursor: "next")
        ])
        let model = ConversationListModel(
            repository: repository,
            isOffline: { false },
            onUnauthorized: {}
        )

        await model.reload()
        await model.reload()

        XCTAssertEqual(model.conversations.map(\.id), [first.id, older.id])
        XCTAssertEqual(model.conversations.first?.title, "First updated")
        XCTAssertEqual(model.nextCursor, "next")
    }

    func testReturningToTheAppShowsWhatChangedElsewhereAndKeepsTheOpenChat() async {
        func chat(_ id: String) -> Conversation { Conversation(id: ConversationID(rawValue: id), title: id) }
        let repository = ConversationListRepositoryDouble(pages: [
            ConversationPage(conversations: [chat("open"), chat("deleted")]),
            ConversationPage(conversations: [chat("from-computer")]),
            ConversationPage(conversations: [])
        ])
        let model = ConversationListModel(repository: repository, isOffline: { false }, onUnauthorized: {})
        await model.reload()

        model.openConversationID = chat("open").id
        await model.refreshOnReturn()
        XCTAssertEqual(model.conversations.map(\.id.rawValue), ["from-computer", "open"])

        // A network that is not back yet changes nothing and says nothing.
        await repository.whileAListIsOnItsWay { throw LibreChatProtocolError.invalidResponse }
        await model.refreshOnReturn()
        XCTAssertEqual(model.conversations.map(\.id.rawValue), ["from-computer", "open"])
        XCTAssertEqual(model.state, .loaded)
    }

    func testAfterAReturnPagingDropsWhatWasDeletedElsewhere() async {
        func chat(_ id: String) -> Conversation { Conversation(id: ConversationID(rawValue: id), title: id) }
        let repository = ConversationListRepositoryDouble(pages: [
            ConversationPage(conversations: [chat("newest")], nextCursor: "2"),
            ConversationPage(conversations: [chat("deleted"), chat("oldest")]),
            ConversationPage(conversations: [chat("from-computer"), chat("newest")], nextCursor: "2"),
            ConversationPage(conversations: [chat("newest")], nextCursor: "3"),
            ConversationPage(conversations: [chat("oldest")])
        ])
        let model = ConversationListModel(repository: repository, isOffline: { false }, onUnauthorized: {})
        await model.reload()
        await model.loadMoreIfNeeded(after: chat("newest"))
        model.includeConversation(chat("open"))
        model.openConversationID = chat("open").id
        await model.refreshOnReturn()

        // The first of the next pages shows nothing new, so the one after it is read too.
        await model.loadMoreIfNeeded(after: model.conversations.last!)

        XCTAssertEqual(model.conversations.map(\.id.rawValue), ["from-computer", "newest", "open", "oldest"])
        XCTAssertNil(model.nextCursor)
    }

    func testAmbiguousConversationDuplicationLocksOneSourceUntilAuthoritativeReload() async {
        let source = Conversation(id: ConversationID(rawValue: "source"), title: "Source")
        let copy = Conversation(id: ConversationID(rawValue: "copy"), title: "Source")
        let repository = ConversationListRepositoryDouble(
            pages: [ConversationPage(conversations: [source])],
            duplicateOutcomes: [
                .failure(.ambiguous),
                .success(ConversationDuplicationResult(conversation: copy, messages: []))
            ]
        )
        let model = ConversationListModel(
            repository: repository,
            isOffline: { false },
            onUnauthorized: {}
        )
        let profileID = ServerProfileID(rawValue: "profile")
        let accountID = AccountID(rawValue: "account")

        let first = await model.duplicate(source, profileID: profileID, accountID: accountID)
        XCTAssertNil(first)
        XCTAssertTrue(model.isDuplicationLocked(source))
        var requestCount = await repository.duplicateRequestCount()
        XCTAssertEqual(requestCount, 1)

        let blocked = await model.duplicate(source, profileID: profileID, accountID: accountID)
        XCTAssertNil(blocked)
        requestCount = await repository.duplicateRequestCount()
        XCTAssertEqual(requestCount, 1)

        await model.reload()
        XCTAssertFalse(model.isDuplicationLocked(source))
        let retried = await model.duplicate(source, profileID: profileID, accountID: accountID)
        XCTAssertEqual(retried, copy)
        XCTAssertEqual(model.conversations.first, copy)
        requestCount = await repository.duplicateRequestCount()
        XCTAssertEqual(requestCount, 2)
    }

    func testNewChatCatalogUsesServerDefaultAndRejectsAChoiceRemovedByRefresh() async {
        let original = ChatTargetOption(
            id: "endpoint:openAI:first",
            label: "First",
            target: ConversationTarget(endpoint: "openAI", model: "first")
        )
        let replacement = ChatTargetOption(
            id: "endpoint:openAI:second",
            label: "Second",
            target: ConversationTarget(endpoint: "openAI", model: "second")
        )
        let profileID = ServerProfileID(rawValue: "profile")
        let accountID = AccountID(rawValue: "account")
        let repository = ConversationListRepositoryDouble(
            pages: [],
            catalogs: [
                TargetCatalogSnapshot(
                    profileID: profileID,
                    accountID: accountID,
                    fetchedAt: Date(timeIntervalSince1970: 1),
                    options: [original],
                    effectiveDefaultOptionID: original.id,
                    agentDiscoveryStatus: .notSupported
                ),
                TargetCatalogSnapshot(
                    profileID: profileID,
                    accountID: accountID,
                    fetchedAt: Date(timeIntervalSince1970: 2),
                    options: [replacement],
                    effectiveDefaultOptionID: replacement.id,
                    agentDiscoveryStatus: .notSupported
                )
            ]
        )
        let model = ConversationListModel(
            repository: repository,
            isOffline: { false },
            onUnauthorized: {}
        )

        await model.loadTargets()
        XCTAssertEqual(model.effectiveDefaultTargetID, original.id)

        await model.loadTargets(forceRefresh: true)
        XCTAssertEqual(model.effectiveDefaultTargetID, replacement.id)
        let staleConversation = await model.createConversation(title: "Stale", target: original)
        XCTAssertNil(staleConversation)
        XCTAssertEqual(
            model.targetError,
            "That model or agent is no longer available. Refresh and choose again."
        )
        XCTAssertEqual(model.creationError, model.targetError)
    }

    func testTargetSelectedFromAnExistingProjectChatCreatesANewScopedLocalDraft() async throws {
        let option = ChatTargetOption(
            id: "endpoint:openAI:next",
            label: "Next model",
            target: ConversationTarget(endpoint: "openAI", model: "next")
        )
        let profileID = ServerProfileID(rawValue: "profile")
        let accountID = AccountID(rawValue: "account")
        let projectID = ProjectID(rawValue: "project")
        let repository = ConversationListRepositoryDouble(
            pages: [],
            catalogs: [TargetCatalogSnapshot(
                profileID: profileID,
                accountID: accountID,
                fetchedAt: Date(timeIntervalSince1970: 1),
                options: [option],
                effectiveDefaultOptionID: option.id,
                agentDiscoveryStatus: .notSupported
            )]
        )
        let model = ConversationListModel(
            repository: repository,
            isOffline: { false },
            onUnauthorized: {}
        )

        await model.loadTargets(forceRefresh: true)
        let created = await model.createConversation(
            title: "New chat",
            target: option,
            projectID: projectID
        )
        let conversation = try XCTUnwrap(created)

        XCTAssertTrue(conversation.id.isLocalDraft)
        XCTAssertEqual(conversation.projectID, projectID)
        XCTAssertEqual(conversation.target, option.target)
        // The unsent canvas is ephemeral: no sidebar row exists until the
        // server assigns a real conversation identity at first send.
        XCTAssertTrue(model.conversations.isEmpty)
        let remembered = await repository.rememberedTargetSelections()
        XCTAssertEqual(remembered.map(\.optionID), [option.id])
        XCTAssertEqual(remembered.map(\.profileID), [profileID])
        XCTAssertEqual(remembered.map(\.accountID), [accountID])
    }

    func testTargetRefreshFailsClosedWhenTheAccountBecomesOffline() async {
        let option = ChatTargetOption(
            id: "endpoint:openAI:online",
            label: "Online model",
            target: ConversationTarget(endpoint: "openAI", model: "online")
        )
        let repository = ConversationListRepositoryDouble(
            pages: [],
            catalogs: [TargetCatalogSnapshot(
                profileID: ServerProfileID(rawValue: "profile"),
                accountID: AccountID(rawValue: "account"),
                fetchedAt: Date(timeIntervalSince1970: 1),
                options: [option],
                effectiveDefaultOptionID: option.id,
                agentDiscoveryStatus: .notSupported
            )]
        )
        let connectivity = MutableOfflineState()
        let model = ConversationListModel(
            repository: repository,
            isOffline: { connectivity.value },
            onUnauthorized: {}
        )

        await model.loadTargets()
        XCTAssertEqual(model.availableTargets, [option])

        connectivity.value = true
        await model.loadTargets(forceRefresh: true)

        XCTAssertTrue(model.availableTargets.isEmpty)
        XCTAssertNil(model.effectiveDefaultTargetID)
        XCTAssertEqual(model.targetError, "Models cannot be loaded without a connection.")
        let created = await model.createConversation(title: "Must not create", target: option)
        XCTAssertNil(created)
        XCTAssertEqual(model.creationError, "New chats are unavailable offline.")
    }

    func testTargetPickerGroupsAuthorizedOptionsWithoutChangingServerOrder() {
        let options = [
            ChatTargetOption(
                id: "endpoint:openAI:model-b",
                label: "OpenAI · Model B",
                target: ConversationTarget(endpoint: "openAI", model: "model-b")
            ),
            ChatTargetOption(
                id: "spec:careful",
                label: "Careful mode",
                subtitle: "Configured by this server",
                target: ConversationTarget(endpoint: "openAI", model: "model-a", spec: "careful")
            ),
            ChatTargetOption(
                id: "agent:saved-agent",
                label: "Research agent",
                target: ConversationTarget(endpoint: "agents", agentID: "saved-agent")
            ),
            ChatTargetOption(
                id: "endpoint:anthropic:model-a",
                label: "Anthropic · Model A",
                target: ConversationTarget(endpoint: "anthropic", model: "model-a")
            )
        ]

        let index = ChatTargetPickerIndex(options: options)

        XCTAssertEqual(index.groups.map(\.category), [.configured, .agents, .models])
        XCTAssertEqual(
            index.groups.first(where: { $0.category == .models })?.options.map(\.id),
            ["endpoint:openAI:model-b", "endpoint:anthropic:model-a"]
        )
    }

    func testPinningAModelBeforeThePinsAreLoadedNeverDropsTheOthers() async {
        let option = ChatTargetOption(
            id: "endpoint:openAI:next",
            label: "Next model",
            target: ConversationTarget(endpoint: "openAI", model: "next")
        )
        for pins in [[ChatFavorite.agent(id: "earlier")], nil] {
            let repository = ConversationListRepositoryDouble(pages: [], serverFavorites: pins)
            let model = ConversationListModel(repository: repository, isOffline: { false }, onUnauthorized: {})

            await model.toggleFavorite(option)

            let saved = await repository.savedFavorites
            XCTAssertEqual(saved, pins.map { [$0 + [.model(endpoint: "openAI", model: "next")]] } ?? [])
        }

        // Shown as not pinned only because the pins were still loading.
        let repository = ConversationListRepositoryDouble(
            pages: [], serverFavorites: [.model(endpoint: "openAI", model: "next")]
        )
        let model = ConversationListModel(repository: repository, isOffline: { false }, onUnauthorized: {})
        await model.toggleFavorite(option)
        let saved = await repository.savedFavorites
        XCTAssertTrue(saved.isEmpty)
        XCTAssertTrue(model.isFavorite(option))
    }

    func testAChatThatStartsWhileTheListLoadsStaysInIt() async {
        func chat(_ id: String) -> Conversation {
            Conversation(id: ConversationID(rawValue: id), title: id, target: ConversationTarget(endpoint: "openAI", model: "next"))
        }
        let draftID = ConversationID(localDraftID: UUID())
        let repository = ConversationListRepositoryDouble(pages: [
            ConversationPage(conversations: [chat("old")]),
            ConversationPage(conversations: [chat("old")], nextCursor: "2"),
            ConversationPage(conversations: [chat("older")])
        ])
        let model = ConversationListModel(repository: repository, isOffline: { false }, onUnauthorized: {})
        let started = chat("started")
        await repository.whileAListIsOnItsWay {
            await MainActor.run { model.replaceConversation(id: draftID, with: started) }
        }

        await model.reload()
        XCTAssertEqual(model.conversations.map(\.id.rawValue), ["started", "old"])

        // Opening a listed chat is no start: when the server drops it, it goes.
        await repository.whileAListIsOnItsWay {
            await MainActor.run { model.replaceConversation(id: started.id, with: started) }
        }
        await model.reload()
        model.includeConversation(chat("second"))
        await model.loadMoreIfNeeded(after: model.conversations.last!)
        XCTAssertEqual(model.conversations.map(\.id.rawValue), ["second", "old", "older"])
    }

    func testTargetPickerSearchMatchesEveryTermAcrossSafePresentationMetadata() {
        let spec = ChatTargetOption(
            id: "spec:careful",
            label: "Careful mode",
            subtitle: "Long-form research",
            target: ConversationTarget(endpoint: "openAI", model: "gpt-test", spec: "careful")
        )
        let agent = ChatTargetOption(
            id: "agent:opaque-server-id",
            label: "Research agent",
            target: ConversationTarget(endpoint: "agents", agentID: "opaque-server-id")
        )
        let index = ChatTargetPickerIndex(options: [spec, agent])

        XCTAssertEqual(index.matching("research long").flatMap(\.options).map(\.id), [spec.id])
        XCTAssertEqual(index.matching("agents research").flatMap(\.options).map(\.id), [agent.id])
        XCTAssertTrue(
            index.matching("opaque-server-id").isEmpty,
            "Raw server agent identifiers must not become presentation search metadata"
        )
        XCTAssertEqual(index.matching("   "), index.groups)
    }
}
