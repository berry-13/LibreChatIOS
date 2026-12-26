import LibreChatDomain
import LibreChatProtocol
import XCTest
@testable import LibreChat

extension ArchitectureTests {
    func testTemporaryChatGenerationUsesExactWireFlagAndNeverPersistsDraft() async throws {
        RepositoryURLProtocolStub.handler = { request in
            switch request.url?.path {
            case "/api/agents/chat/agents":
                let object = try XCTUnwrap(
                    JSONSerialization.jsonObject(with: Self.bodyData(for: request)) as? [String: Any]
                )
                XCTAssertEqual(object["isTemporary"] as? Bool, true)
                XCTAssertEqual(object["text"] as? String, "Private prompt")
                XCTAssertEqual((object["generationProtocolVersion"] as? NSNumber)?.intValue, 2)
                return (
                    Self.response(for: request, status: 200),
                    Data(#"{"conversationId":"temporary-canonical","status":"settled","generationProtocolVersion":2}"#.utf8)
                )
            default:
                XCTFail("Unexpected Temporary Chat request: \(request.url?.path ?? "nil")")
                return (Self.response(for: request, status: 404), Data())
            }
        }
        let dependencies = try AppDependencies(inMemory: true)
        let (repository, _) = try await makeRepository(dependencies: dependencies)
        let conversation = try await repository.createConversation(
            title: "Temporary",
            target: ConversationTarget(endpoint: "agents", agentID: "agent-1"),
            isTemporary: true
        )

        await repository.saveDraft("must not persist", conversationID: conversation.id, accountID: AccountID(rawValue: "account"))
        let storedDraft = try await dependencies.cache.draft(
            profileID: ServerProfileID(rawValue: "profile"),
            accountID: AccountID(rawValue: "account"),
            conversationID: conversation.id
        )
        XCTAssertEqual(storedDraft, "")

        let outcome = try await repository.send(ChatRequest(
            profileID: ServerProfileID(rawValue: "profile"),
            accountID: AccountID(rawValue: "account"),
            conversation: conversation,
            text: "Private prompt"
        ))
        guard case let .settled(conversationID) = outcome else {
            return XCTFail("Expected the terminal Temporary Chat receipt")
        }
        XCTAssertEqual(conversationID, ConversationID(rawValue: "temporary-canonical"))
    }

    func testModelSpecGenerationCarriesExactBrowserCompanionConfiguration() async throws {
        RepositoryURLProtocolStub.handler = { request in
            guard request.url?.path == "/api/agents/chat/openAI" else {
                XCTFail("Unexpected model-spec request: \(request.url?.path ?? "nil")")
                return (Self.response(for: request, status: 404), Data())
            }
            let object = try XCTUnwrap(
                JSONSerialization.jsonObject(with: Self.bodyData(for: request)) as? [String: Any]
            )
            XCTAssertEqual(object["spec"] as? String, "research")
            let ephemeral = try XCTUnwrap(object["ephemeralAgent"] as? [String: Any])
            XCTAssertEqual(ephemeral["mcp"] as? [String], ["docs", "search"])
            XCTAssertEqual(ephemeral["web_search"] as? Bool, true)
            XCTAssertEqual(ephemeral["file_search"] as? Bool, false)
            XCTAssertEqual(ephemeral["execute_code"] as? Bool, true)
            XCTAssertEqual(ephemeral["memory"] as? Bool, true)
            XCTAssertEqual(ephemeral["artifacts"] as? String, "default")
            return (
                Self.response(for: request, status: 200),
                Data(#"{"conversationId":"canonical","status":"settled","generationProtocolVersion":2}"#.utf8)
            )
        }
        let (repository, _) = try await makeRepository()
        let conversation = try await repository.createConversation(
            title: "Spec",
            target: ConversationTarget(
                endpoint: "openAI",
                model: "gpt",
                spec: "research",
                ephemeralAgent: EphemeralAgentConfiguration(
                    mcpServers: ["docs", "search"],
                    webSearch: true,
                    fileSearch: false,
                    executeCode: true,
                    memory: true,
                    artifacts: .serverDefault
                )
            )
        )

        let outcome = try await repository.send(ChatRequest(
            profileID: ServerProfileID(rawValue: "profile"),
            accountID: AccountID(rawValue: "account"),
            conversation: conversation,
            text: "Research this"
        ))

        guard case let .settled(conversationID) = outcome else {
            return XCTFail("Expected a settled model-spec receipt")
        }
        XCTAssertEqual(conversationID, ConversationID(rawValue: "canonical"))
    }

    func testAuthoritativeConversationHydrationRestoresVisibleModelSpecCompanion() async throws {
        RepositoryURLProtocolStub.handler = { request in
            switch request.url?.path {
            case "/api/config":
                return (
                    Self.response(for: request, status: 200),
                    Data(#"{"modelSpecs":{"list":[{"name":"research","preset":{"endpoint":"openAI","model":"gpt"},"artifacts":"diagram","webSearch":true}]}}"#.utf8)
                )
            case "/api/auth/mobile/config", "/api/files/speech/config/get":
                return (Self.response(for: request, status: 404), Data())
            case "/api/endpoints":
                return (Self.response(for: request, status: 200), Data(#"{"openAI":{}}"#.utf8))
            case "/api/convos/conversation":
                return (
                    Self.response(for: request, status: 200),
                    Data(#"{"conversationId":"conversation","title":"Research","endpoint":"openAI","model":"gpt","spec":"research"}"#.utf8)
                )
            default:
                XCTFail("Unexpected hydration request: \(request.url?.path ?? "nil")")
                return (Self.response(for: request, status: 404), Data())
            }
        }
        let (repository, _) = try await makeRepository()
        _ = try await repository.discoverCapabilities(authenticated: true)

        let conversation = try await repository.conversation(
            id: ConversationID(rawValue: "conversation")
        )

        XCTAssertEqual(conversation.target?.ephemeralAgent, EphemeralAgentConfiguration(
            webSearch: true,
            artifacts: .named("diagram")
        ))
    }

    func testDiscoveringServerTemporaryChatPurgesPreviouslyCachedContent() async throws {
        let dependencies = try AppDependencies(inMemory: true)
        let profileID = ServerProfileID(rawValue: "profile")
        let accountID = AccountID(rawValue: "account")
        let conversationID = ConversationID(rawValue: "temporary-server")
        try await dependencies.cache.save(
            page: ConversationPage(conversations: [
                Conversation(id: conversationID, title: "Previously cached")
            ]),
            profileID: profileID,
            accountID: accountID,
            completeSynchronization: false
        )
        try await dependencies.cache.save(
            messages: [ChatMessage(
                id: MessageID(rawValue: "private-message"),
                conversationID: conversationID,
                content: [.text("private")],
                author: .user
            )],
            profileID: profileID,
            accountID: accountID,
            conversationID: conversationID
        )
        try await dependencies.cache.saveDraft(
            "private draft",
            profileID: profileID,
            accountID: accountID,
            conversationID: conversationID
        )
        RepositoryURLProtocolStub.handler = { request in
            XCTAssertEqual(request.url?.path, "/api/convos/temporary-server")
            let body = #"{"conversationId":"temporary-server","title":"Temporary","endpoint":"agents","agent_id":"agent-1","isTemporary":true,"expiredAt":"2030-01-02T03:04:05Z"}"#
            return (Self.response(for: request, status: 200), Data(body.utf8))
        }
        let (repository, _) = try await makeRepository(dependencies: dependencies)

        let discovered = try await repository.conversation(id: conversationID)
        XCTAssertTrue(discovered.isTemporaryConversation)
        let cachedPage = try await dependencies.cache.conversations(
            profileID: profileID,
            accountID: accountID,
            limit: 25
        )
        let cachedMessages = try await dependencies.cache.messages(
            profileID: profileID,
            accountID: accountID,
            conversationID: conversationID
        )
        let cachedDraft = try await dependencies.cache.draft(
            profileID: profileID,
            accountID: accountID,
            conversationID: conversationID
        )
        XCTAssertFalse(cachedPage?.conversations.contains { $0.id == conversationID } == true)
        XCTAssertTrue(cachedMessages.isEmpty)
        XCTAssertEqual(cachedDraft, "")
    }

    func testTemporaryConversationsStayOutOfConversationListPresentation() async {
        let temporary = Conversation(
            id: ConversationID(rawValue: "temporary"),
            title: "Temporary",
            isTemporary: true
        )
        let permanent = Conversation(id: ConversationID(rawValue: "permanent"), title: "Permanent")
        let repository = ConversationListRepositoryDouble(pages: [
            ConversationPage(conversations: [temporary, permanent])
        ])
        let model = ConversationListModel(
            repository: repository,
            isOffline: { false },
            onUnauthorized: {}
        )

        await model.loadIfNeeded()
        XCTAssertEqual(model.conversations.map(\.id), [temporary.id, permanent.id])
        XCTAssertEqual(model.listedConversations.map(\.id), [permanent.id])
    }

    func testGenerationStartRetriesExactRequestWithPredecessorFence() async throws {
        let recorder = RepositoryRequestRecorder()
        RepositoryURLProtocolStub.handler = { request in
            switch request.url?.path {
            case "/api/convos/conversation":
                let body = #"{"conversationId":"conversation","title":"Test","endpoint":"agents","agent_id":"agent-1","chatProjectId":"project-1"}"#
                return (Self.response(for: request, status: 200), Data(body.utf8))
            case "/api/agents/chat/agents":
                XCTAssertEqual(request.value(forHTTPHeaderField: "X-LibreChat-Generation-Protocol"), "2")
                let body = try Self.bodyData(for: request)
                let object = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
                recorder.record(clientRequestID: object["clientRequestId"] as? String)
                XCTAssertEqual((object["expectedPredecessorCreatedAt"] as? NSNumber)?.int64Value, 1_000)
                XCTAssertEqual(object["parentMessageId"] as? String, "assistant-parent")
                XCTAssertEqual(object["chatProjectId"] as? String, "project-1")
                XCTAssertEqual(
                    (object["files"] as? [[String: Any]])?.first?["file_id"] as? String,
                    "uploaded-file"
                )
                if recorder.count < 5 {
                    return (Self.response(for: request, status: 503, headers: ["Retry-After": "0"]), Data(#"{"code":"SERVER_NOT_READY","error":"Retry"}"#.utf8))
                }
                let response = #"{"conversationId":"conversation","status":"settled","generationProtocolVersion":2}"#
                return (Self.response(for: request, status: 200), Data(response.utf8))
            default:
                XCTFail("Unexpected request: \(request.url?.absoluteString ?? "nil")")
                return (Self.response(for: request, status: 404), Data())
            }
        }
        let (repository, _) = try await makeRepository()
        let conversation = Conversation(
            id: ConversationID(rawValue: "conversation"),
            title: "Test",
            target: ConversationTarget(
                endpoint: "agents",
                agentID: "agent-1",
                parentMessageID: MessageID(rawValue: "stale-conversation-parent")
            ),
            projectID: ProjectID(rawValue: "project-1")
        )

        let outcome = try await repository.send(ChatRequest(
            profileID: ServerProfileID(rawValue: "profile"),
            accountID: AccountID(rawValue: "account"),
            conversation: conversation,
            parentMessageID: MessageID(rawValue: "assistant-parent"),
            text: "Hello",
            attachments: [UploadedFile(id: "uploaded-file", filename: "brief.pdf")],
            expectedPredecessorCreatedAt: 1_000
        ))

        XCTAssertEqual(recorder.count, 5)
        XCTAssertEqual(recorder.uniqueClientRequestIDs.count, 1)
        guard case let .settled(conversationID) = outcome else {
            return XCTFail("A settled receipt must not create a synthetic stream handle")
        }
        XCTAssertEqual(conversationID, conversation.id)
    }

    func testGenerationStartRejectsImplicitOrExplicitRootWhenExistingHistoryIsNotEmpty() async throws {
        RepositoryURLProtocolStub.handler = { request in
            switch request.url?.path {
            case "/api/convos/conversation":
                let body = #"{"conversationId":"conversation","title":"Test","endpoint":"agents","agent_id":"agent-1"}"#
                return (Self.response(for: request, status: 200), Data(body.utf8))
            case "/api/messages/conversation":
                let body = #"[{"messageId":"persisted-root","conversationId":"conversation","sender":"User","isCreatedByUser":true,"text":"Hello"}]"#
                return (Self.response(for: request, status: 200), Data(body.utf8))
            default:
                XCTFail("A root branch parent must not start generation for nonempty history")
                return (Self.response(for: request, status: 500), Data())
            }
        }
        let (repository, _) = try await makeRepository()

        let rootRepresentations: [MessageID?] = [
            nil,
            MessageID(rawValue: "00000000-0000-0000-0000-000000000000"),
            MessageID(rawValue: "NO_PARENT")
        ]
        for parentMessageID in rootRepresentations {
            await assertUnsupported {
                _ = try await repository.send(ChatRequest(
                    profileID: ServerProfileID(rawValue: "profile"),
                    accountID: AccountID(rawValue: "account"),
                    conversation: Conversation(
                        id: ConversationID(rawValue: "conversation"),
                        title: "Test",
                        target: ConversationTarget(endpoint: "agents", agentID: "agent-1")
                    ),
                    parentMessageID: parentMessageID,
                    text: "Follow up"
                ))
            }
        }
    }

    func testGenerationStartUsesRootSentinelOnlyAfterExistingHistoryIsConfirmedEmpty() async throws {
        RepositoryURLProtocolStub.handler = { request in
            switch request.url?.path {
            case "/api/convos/conversation":
                let body = #"{"conversationId":"conversation","title":"Test","endpoint":"agents","agent_id":"agent-1"}"#
                return (Self.response(for: request, status: 200), Data(body.utf8))
            case "/api/messages/conversation":
                return (Self.response(for: request, status: 200), Data("[]".utf8))
            case "/api/agents/chat/agents":
                let body = try Self.bodyData(for: request)
                let object = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
                XCTAssertEqual(
                    object["parentMessageId"] as? String,
                    "00000000-0000-0000-0000-000000000000"
                )
                let response = #"{"conversationId":"conversation","status":"settled","generationProtocolVersion":2}"#
                return (Self.response(for: request, status: 200), Data(response.utf8))
            default:
                XCTFail("Unexpected request: \(request.url?.absoluteString ?? "nil")")
                return (Self.response(for: request, status: 404), Data())
            }
        }
        let (repository, _) = try await makeRepository()

        let outcome = try await repository.send(ChatRequest(
            profileID: ServerProfileID(rawValue: "profile"),
            accountID: AccountID(rawValue: "account"),
            conversation: Conversation(
                id: ConversationID(rawValue: "conversation"),
                title: "Test",
                target: ConversationTarget(endpoint: "agents", agentID: "agent-1")
            ),
            text: "First message"
        ))

        guard case let .settled(conversationID) = outcome else {
            return XCTFail("An empty authoritative history should permit a root send")
        }
        XCTAssertEqual(conversationID, ConversationID(rawValue: "conversation"))
    }

    func testGenerationStartRejectsClientLocalParentBeforeTransport() async throws {
        RepositoryURLProtocolStub.handler = { request in
            XCTFail("A client-local parent must be rejected before transport: \(request.url?.absoluteString ?? "nil")")
            return (Self.response(for: request, status: 500), Data())
        }
        let (repository, _) = try await makeRepository()

        await assertUnsupported {
            _ = try await repository.send(ChatRequest(
                profileID: ServerProfileID(rawValue: "profile"),
                accountID: AccountID(rawValue: "account"),
                conversation: Conversation(
                    id: ConversationID(rawValue: "conversation"),
                    title: "Test",
                    target: ConversationTarget(endpoint: "agents", agentID: "agent-1")
                ),
                parentMessageID: MessageID(rawValue: "local-assistant-unconfirmed"),
                text: "Follow up"
            ))
        }
    }

    func testGenerationStartRejectsMalformedOrUnknownReceiptIdentities() async throws {
        let malformedReceipts = [
            #"{"conversationId":"conversation","streamId":"different","generationCreatedAt":1000,"generationProtocolVersion":2,"status":"started"}"#,
            #"{"conversationId":"conversation","streamId":"conversation","generationCreatedAt":-1,"generationProtocolVersion":2,"status":"started"}"#,
            #"{"conversationId":"conversation","streamId":"conversation","generationCreatedAt":1000,"generationProtocolVersion":2,"status":"mystery"}"#,
            #"{"status":"settled","generationProtocolVersion":2}"#
        ]

        for receipt in malformedReceipts {
            RepositoryURLProtocolStub.handler = { request in
                XCTAssertEqual(request.url?.path, "/api/agents/chat/agents")
                return (Self.response(for: request, status: 200), Data(receipt.utf8))
            }
            let (repository, _) = try await makeRepository()

            do {
                _ = try await repository.send(ChatRequest(
                    profileID: ServerProfileID(rawValue: "profile"),
                    accountID: AccountID(rawValue: "account"),
                    conversation: Conversation(
                        id: ConversationID(rawValue: "new"),
                        title: "New chat",
                        target: ConversationTarget(endpoint: "agents", agentID: "agent-1")
                    ),
                    text: "Hello"
                ))
                XCTFail("Malformed start receipt was accepted: \(receipt)")
            } catch let error as LibreChatProtocolError {
                XCTAssertEqual(error, .invalidResponse)
            }
        }
    }
}
