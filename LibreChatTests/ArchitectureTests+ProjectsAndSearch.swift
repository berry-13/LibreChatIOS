import LibreChatDomain
import LibreChatProtocol
import XCTest
@testable import LibreChat

extension ArchitectureTests {
    func testProjectModelPreservesEmptyDescriptionAsClearCommand() async {
        let repository = ProjectRepositoryDouble()
        let model = ProjectListModel(
            repository: repository,
            isOffline: { false },
            onUnauthorized: {}
        )
        let id = ProjectID(rawValue: "project")

        let updated = await model.updateProject(id: id, description: "   ")
        let captured = await repository.capturedUpdate()

        XCTAssertEqual(captured?.description, "")
        XCTAssertEqual(updated?.description, "")
    }

    func testProjectSearchOptimismMatchesServerNameOnlySemantics() async throws {
        let repository = ProjectRepositoryDouble()
        let model = ProjectListModel(
            repository: repository,
            isOffline: { false },
            onUnauthorized: {},
            debounce: {}
        )
        model.searchQuery = "needle"
        model.searchChanged()
        try await Task.sleep(for: .milliseconds(30))

        _ = await model.createProject(name: "Other", description: "needle appears only here")

        XCTAssertTrue(model.projects.isEmpty)
    }

    func testStaleProjectPaginationFailureCannotExpireNewerSearch() async throws {
        let repository = ProjectPaginationRaceRepositoryDouble()
        var didExpireSession = false
        let model = ProjectListModel(
            repository: repository,
            isOffline: { false },
            onUnauthorized: { didExpireSession = true },
            debounce: {}
        )
        await model.reload()
        let last = try XCTUnwrap(model.projects.last)

        let stalePage = Task { await model.loadMoreIfNeeded(after: last) }
        try await Task.sleep(for: .milliseconds(20))
        model.searchQuery = "fresh"
        await model.reload()
        await stalePage.value

        XCTAssertFalse(didExpireSession)
        XCTAssertEqual(model.state, .loaded)
        XCTAssertEqual(model.projects.map(\.name), ["Fresh result"])
    }

    func testSearchModelRejectsLateResultsWhenQueryCyclesBack() async throws {
        let repository = SearchRepositoryDouble()
        let model = SearchModel(
            repository: repository,
            isOffline: { false },
            onUnauthorized: {},
            debounce: {}
        )

        model.query = "alpha"
        model.queryChanged()
        try await Task.sleep(for: .milliseconds(20))
        model.query = "beta"
        model.queryChanged()
        try await Task.sleep(for: .milliseconds(20))
        model.query = "alpha"
        model.queryChanged()
        try await Task.sleep(for: .milliseconds(350))

        XCTAssertEqual(model.state, .loaded)
        XCTAssertEqual(model.chats.map(\.conversation.title), ["Fresh alpha"])
    }

    func testSearchModelFiltersSavedConversationTitlesAndModelsOffline() async throws {
        let repository = SearchRepositoryDouble(cached: [
            Conversation(id: .init(rawValue: "title"), title: "Swift concurrency", model: "other"),
            Conversation(id: .init(rawValue: "model"), title: "Architecture", model: "swift-model"),
            Conversation(id: .init(rawValue: "miss"), title: "Cooking", model: "chef")
        ])
        let model = SearchModel(
            repository: repository,
            isOffline: { true },
            onUnauthorized: {},
            debounce: {}
        )

        model.query = "swift"
        model.queryChanged()
        try await Task.sleep(for: .milliseconds(50))

        XCTAssertEqual(model.chats.map(\.id.rawValue), ["title", "model"])
        XCTAssertEqual(model.state, .loaded)
        XCTAssertEqual(model.problem, .noConnection)
    }

    func testSearchAnswersFromTheListBeforeTheServerIsAsked() {
        let listed = [
            Conversation(id: .init(rawValue: "old"), title: "Trip to Vienna", updatedAt: Date(timeIntervalSince1970: 1)),
            Conversation(id: .init(rawValue: "recent"), title: "Vienna hotels", updatedAt: Date(timeIntervalSince1970: 2)),
            Conversation(id: .init(rawValue: "miss"), title: "Cooking")
        ]
        let model = SearchModel(
            repository: SearchRepositoryDouble(), isOffline: { false }, onUnauthorized: {},
            listedConversations: { listed }
        )

        model.query = "vie"
        model.queryChanged()

        XCTAssertEqual(model.chats.map(\.id.rawValue), ["recent", "old"])
        XCTAssertEqual(model.state, .searching)

        model.query = "vienna h"
        model.queryChanged()
        XCTAssertEqual(model.chats.map(\.id.rawValue), ["recent"])

        model.query = ""
        model.queryChanged()
        XCTAssertTrue(model.chats.isEmpty)
        XCTAssertEqual(model.state, .idle)
    }

    func testChatFoundByItsTextShowsThatTextBelowTitleHits() async throws {
        let model = SearchModel(
            repository: SearchRepositoryDouble(hits: [
                found("m1", in: "beta", "Nothing about it"),
                found("m2", in: "trip", "We should take the beta version")
            ]),
            isOffline: { false }, onUnauthorized: {}, debounce: {}
        )

        model.query = "beta"
        model.queryChanged()
        try await waitUntil { model.state == .loaded }

        XCTAssertEqual(model.chats.map(\.id.rawValue), ["beta", "trip"])
        XCTAssertNil(model.chats.first?.message)
        XCTAssertEqual(model.chats.last?.message?.excerpt, "We should take the beta version")
        XCTAssertEqual(model.messages.map(\.id.rawValue), ["m1", "m2"])
        XCTAssertNil(model.problem)
    }

    func testPageWithoutNewChatsIsNotTheEndOfTheSearch() async throws {
        let deleted = Conversation(id: .init(rawValue: "deleted"), title: "Paged and deleted elsewhere")
        let model = SearchModel(
            repository: SearchRepositoryDouble(cached: [deleted]), isOffline: { false }, onUnauthorized: {}, debounce: {}
        )
        model.query = "paged"
        model.queryChanged()
        try await waitUntil { model.state == .loaded && model.chats.count == 2 }

        await model.loadMoreIfNeeded(after: try XCTUnwrap(model.chats.last))

        XCTAssertEqual(model.chats.map(\.id.rawValue), ["first", "last"])
        XCTAssertNil(model.nextConversationCursor)
    }

    func testChatGoesToThePieceOfTheReplyWithMostOfTheWords() {
        let message = ChatMessage(
            id: .init(rawValue: "m"), conversationID: .init(rawValue: "c"),
            content: [.text("I will look for a train."), .text("Found it.\nThe train to Vienna leaves at 19:40.")],
            author: .assistant(name: "Helper")
        )
        XCTAssertEqual(
            FoundText(SearchWords("vienna train"), in: message)?.text,
            "Found it.\nThe train to Vienna leaves at 19:40."
        )
        XCTAssertNil(FoundText(SearchWords("zeppelin"), in: message))
    }

    func testAHitWithoutMarksSaysWhereItsWordsAre() {
        let message = ChatMessage(
            id: .init(rawValue: "m"), conversationID: .init(rawValue: "c"),
            content: [
                .reasoning("Maybe a zeppelin?"),
                .text("Take the train, [read more](https://example.com/ballast).\n\n```\n[a](b/rudder)\n```\n\n:::artifact{identifier=\"a\" type=\"text/plain\" title=\"Plan\"}\nBring a parachute\n:::")
            ],
            author: .assistant(name: "Helper")
        )
        func reason(_ words: String) -> String { SearchWords(words).reasonForNoMark(in: message) }
        XCTAssertTrue(reason("zeppelin").contains("in the thoughts"))
        XCTAssertTrue(reason("parachute").contains("in an artifact"))
        XCTAssertTrue(reason("trian").contains("similar word"))
        XCTAssertNil(FoundText(SearchWords("ballast"), in: message), "The address of a link is not on the screen")
        XCTAssertTrue(reason("ballast").contains("address of a link"))
        XCTAssertNotNil(FoundText(SearchWords("rudder"), in: message), "Inside code it is")
    }

    func testLostConnectionStillFindsWhatIsSaved() async throws {
        let saved = Conversation(id: .init(rawValue: "saved"), title: "Saved gamma")
        let model = SearchModel(
            repository: SearchRepositoryDouble(
                cached: [saved], savedHits: [found("m1", in: "text", "The gamma rays")],
                failure: .transport("The Internet connection appears to be offline.")
            ),
            isOffline: { false }, onUnauthorized: {}, debounce: {}
        )

        model.query = "gamma"
        model.queryChanged()
        try await waitUntil { model.state == .loaded }

        XCTAssertEqual(model.chats.map(\.id.rawValue), ["saved", "text"])
        XCTAssertEqual(model.problem, .noConnection)
    }

    private func found(_ id: String, in conversation: String, _ text: String) -> MessageSearchResult {
        MessageSearchResult(
            message: ChatMessage(
                id: MessageID(rawValue: id), conversationID: ConversationID(rawValue: conversation),
                content: [.text(text)], author: .user
            ),
            conversationTitle: "Chat \(conversation)"
        )
    }

    private func waitUntil(_ condition: () -> Bool) async throws {
        for _ in 0..<200 where !condition() { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(condition())
    }

    func testSavedMessagesAreFoundOnlyInListedChatsOfTheSameAccount() async throws {
        let dependencies = try AppDependencies(inMemory: true)
        let (repository, _) = try await makeRepository(dependencies: dependencies)
        let profileID = ServerProfileID(rawValue: "profile")
        func save(_ id: String, account: String, isListed: Bool = true) async throws {
            let conversation = Conversation(id: .init(rawValue: id), title: "Chat \(id)")
            let accountID = AccountID(rawValue: account)
            if isListed {
                try await dependencies.cache.save(
                    page: ConversationPage(conversations: [conversation]), profileID: profileID,
                    accountID: accountID, completeSynchronization: false
                )
            }
            try await dependencies.cache.save(
                messages: [found("\(id)-hit", in: id, "A needle here").message, found("\(id)-miss", in: id, "Hay").message],
                profileID: profileID, accountID: accountID, conversationID: conversation.id
            )
        }
        try await save("mine", account: "account")
        try await save("gone", account: "account", isListed: false)
        try await save("theirs", account: "other")

        let results = try await repository.searchSavedMessages(SearchWords("NEEDLE"))

        XCTAssertEqual(results.map(\.id.rawValue), ["mine-hit"])
        XCTAssertEqual(results.first?.conversationTitle, "Chat mine")
    }

    func testRepositoryConversationSearchUsesCurrentRouteAndOpaqueCursor() async throws {
        RepositoryURLProtocolStub.handler = { request in
            XCTAssertEqual(request.httpMethod, "GET")
            XCTAssertEqual(request.url?.path, "/api/convos")
            let queryItems = try XCTUnwrap(
                URLComponents(url: XCTUnwrap(request.url), resolvingAgainstBaseURL: false)?.queryItems
            )
            let values = Dictionary(uniqueKeysWithValues: queryItems.compactMap { item in
                item.value.map { (item.name, $0) }
            })
            XCTAssertEqual(values["search"], "release notes")
            XCTAssertEqual(values["cursor"], "opaque+/=cursor")
            XCTAssertEqual(values["limit"], "12")
            XCTAssertEqual(values["isArchived"], "false")
            XCTAssertEqual(values["sortBy"], "updatedAt")
            XCTAssertEqual(values["sortDirection"], "desc")
            return (
                Self.response(for: request, status: 200),
                Data(#"{"conversations":[{"conversationId":"match","title":"Release notes"}],"nextCursor":"page-two"}"#.utf8)
            )
        }
        let (repository, _) = try await makeRepository()

        let page = try await repository.searchConversations(
            query: "  release notes  ",
            cursor: "opaque+/=cursor",
            limit: 12
        )

        XCTAssertEqual(page.conversations.map(\.id), [ConversationID(rawValue: "match")])
        XCTAssertEqual(page.nextCursor, "page-two")
    }

    func testRepositoryMessageSearchUsesMessagesRouteAndPreservesConversationContext() async throws {
        RepositoryURLProtocolStub.handler = { request in
            XCTAssertEqual(request.httpMethod, "GET")
            XCTAssertEqual(request.url?.path, "/api/messages")
            let queryItems = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems
            XCTAssertEqual(queryItems, [URLQueryItem(name: "search", value: "needle")])
            return (
                Self.response(for: request, status: 200),
                Data(#"{"messages":[{"messageId":"message","conversationId":"conversation","title":"Found chat","model":"gpt-test","endpoint":"openAI","iconURL":"https://chat.example.com/icon.png","sender":"Assistant","text":"The needle is here","unknown":"ignored"}],"nextCursor":null}"#.utf8)
            )
        }
        let (repository, _) = try await makeRepository()

        let page = try await repository.searchMessages(query: " needle ")

        XCTAssertNil(page.nextCursor)
        XCTAssertEqual(page.results.count, 1)
        XCTAssertEqual(page.results[0].conversationTitle, "Found chat")
        XCTAssertEqual(page.results[0].message.conversationID, ConversationID(rawValue: "conversation"))
        XCTAssertEqual(page.results[0].message.plainText, "The needle is here")
        XCTAssertEqual(page.results[0].endpoint, "openAI")
        XCTAssertEqual(page.results[0].iconURL?.absoluteString, "https://chat.example.com/icon.png")
    }

    func testRepositoryProjectsAndMembershipUsePinnedRoutes() async throws {
        let projectID = ProjectID(rawValue: "507f1f77bcf86cd799439011")
        let conversationID = ConversationID(rawValue: "conversation")
        RepositoryURLProtocolStub.handler = { request in
            switch (request.httpMethod, request.url?.path) {
            case ("GET", "/api/projects"):
                let query = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
                XCTAssertTrue(query.contains(URLQueryItem(name: "cursor", value: "opaque-project-cursor")))
                XCTAssertTrue(query.contains(URLQueryItem(name: "limit", value: "25")))
                return (
                    Self.response(for: request, status: 200),
                    Data(#"{"projects":[{"_id":"507f1f77bcf86cd799439011","name":"Research","conversationCount":1}],"nextCursor":null}"#.utf8)
                )
            case ("PUT", "/api/projects/conversations/conversation"):
                let body = try JSONSerialization.jsonObject(with: Self.bodyData(for: request)) as? [String: Any]
                XCTAssertEqual(body?["projectId"] as? String, projectID.rawValue)
                return (
                    Self.response(for: request, status: 200),
                    Data(#"{"conversation":{"conversationId":"conversation","title":"Moved","chatProjectId":"507f1f77bcf86cd799439011"},"previousProjectId":null,"projectId":"507f1f77bcf86cd799439011"}"#.utf8)
                )
            case ("DELETE", "/api/projects/507f1f77bcf86cd799439011"):
                return (
                    Self.response(for: request, status: 200),
                    Data(#"{"deletedCount":1,"modifiedCount":1}"#.utf8)
                )
            case ("GET", "/api/convos"):
                let query = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
                XCTAssertTrue(query.contains(URLQueryItem(name: "projectId", value: projectID.rawValue)))
                return (
                    Self.response(for: request, status: 200),
                    Data(#"{"conversations":[{"conversationId":"conversation","title":"Moved","chatProjectId":"507f1f77bcf86cd799439011"}],"nextCursor":null}"#.utf8)
                )
            default:
                XCTFail("Unexpected project request: \(request.httpMethod ?? "nil") \(request.url?.path ?? "nil")")
                return (Self.response(for: request, status: 500), Data())
            }
        }
        let dependencies = try AppDependencies(inMemory: true)
        let (repository, _) = try await makeRepository(dependencies: dependencies)

        let projects = try await repository.projects(options: .init(
            cursor: "opaque-project-cursor",
            limit: 25
        ))
        let assignment = try await repository.assignConversation(id: conversationID, to: projectID)
        let conversations = try await repository.projectConversations(
            projectID: projectID,
            cursor: nil,
            limit: 25
        )
        try await dependencies.cache.save(
            page: ConversationPage(conversations: [
                assignment.conversation,
                Conversation(
                    id: .init(rawValue: "unrelated"),
                    title: "Elsewhere",
                    projectID: .init(rawValue: "other-project")
                )
            ]),
            profileID: .init(rawValue: "profile"),
            accountID: .init(rawValue: "account"),
            completeSynchronization: false
        )
        let deletion = try await repository.deleteProject(id: projectID)

        XCTAssertEqual(projects.projects.first?.id, projectID)
        XCTAssertEqual(assignment.conversation.projectID, projectID)
        XCTAssertEqual(conversations.conversations.first?.projectID, projectID)
        XCTAssertEqual(deletion.deletedCount, 1)
        let cached = try await dependencies.cache.conversations(
            profileID: .init(rawValue: "profile"),
            accountID: .init(rawValue: "account"),
            limit: 25
        )
        XCTAssertNil(cached?.conversations.first(where: { $0.id == conversationID })?.projectID)
        XCTAssertEqual(
            cached?.conversations.first(where: { $0.id.rawValue == "unrelated" })?.projectID,
            ProjectID(rawValue: "other-project")
        )
    }
}
