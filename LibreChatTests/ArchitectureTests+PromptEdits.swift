import LibreChatDomain
import LibreChatProtocol
import XCTest
@testable import LibreChat

extension ArchitectureTests {
    func testPromptEditResubmitsAsExactUserSiblingWithoutMutatingHistory() async throws {
        let requestID = UUID(uuidString: "00000000-0000-0000-0000-000000000042")!
        let messageID = MessageID(rawValue: "client-message-42")
        let recorder = RepositoryRequestRecorder()
        RepositoryURLProtocolStub.handler = { request in
            switch request.url?.path {
            case "/api/convos/conversation":
                return (
                    Self.response(for: request, status: 200),
                    Data(#"{"conversationId":"conversation","title":"Test","endpoint":"agents","agent_id":"agent-1","model":"agent-model"}"#.utf8)
                )
            case "/api/messages/conversation":
                // The selected source is not the flat-history tail. Its
                // direct parent is the only valid branch anchor.
                let history = #"""
                [
                  {"messageId":"assistant-parent","conversationId":"conversation","sender":"Assistant","text":"Earlier","isCreatedByUser":false},
                  {"messageId":"source-user","conversationId":"conversation","parentMessageId":"assistant-parent","sender":"User","text":"Original prompt","isCreatedByUser":true},
                  {"messageId":"other-sibling","conversationId":"conversation","parentMessageId":"assistant-parent","sender":"User","text":"Later branch","isCreatedByUser":true}
                ]
                """#
                return (Self.response(for: request, status: 200), Data(history.utf8))
            case "/api/agents/chat/status/conversation":
                return (
                    Self.response(for: request, status: 200),
                    Data(#"{"active":false,"status":"complete","generationProtocolVersion":2}"#.utf8)
                )
            case "/api/agents/chat/agents":
                let object = try XCTUnwrap(
                    JSONSerialization.jsonObject(with: Self.bodyData(for: request)) as? [String: Any]
                )
                recorder.record(clientRequestID: object["clientRequestId"] as? String)
                XCTAssertEqual(object["clientRequestId"] as? String, requestID.uuidString)
                XCTAssertEqual(object["messageId"] as? String, messageID.rawValue)
                XCTAssertEqual(object["parentMessageId"] as? String, "assistant-parent")
                XCTAssertEqual(object["conversationId"] as? String, "conversation")
                XCTAssertEqual(object["text"] as? String, "Revised prompt")
                XCTAssertEqual((object["generationProtocolVersion"] as? NSNumber)?.intValue, 2)
                XCTAssertEqual(object["isRegenerate"] as? Bool, false)
                XCTAssertEqual(object["isContinued"] as? Bool, false)
                XCTAssertNil(object["editedContent"])
                XCTAssertNil(object["isEdited"])
                XCTAssertNotEqual(object["messageId"] as? String, "source-user")
                XCTAssertEqual((object["files"] as? [[String: Any]])?.count, 0)
                return (
                    Self.response(for: request, status: 200),
                    Data(#"{"conversationId":"conversation","status":"settled","generationProtocolVersion":2}"#.utf8)
                )
            default:
                XCTFail("Unexpected prompt-edit request: \(request.url?.absoluteString ?? "nil")")
                return (Self.response(for: request, status: 404), Data())
            }
        }
        let (repository, _) = try await makeRepository()
        let conversation = Conversation(
            id: ConversationID(rawValue: "conversation"),
            title: "Test",
            model: "agent-model",
            target: ConversationTarget(endpoint: "agents", model: "agent-model", agentID: "agent-1")
        )

        let outcome = try await repository.send(ChatRequest(
            profileID: ServerProfileID(rawValue: "profile"),
            accountID: AccountID(rawValue: "account"),
            conversation: conversation,
            text: "Revised prompt",
            clientRequestID: requestID,
            clientMessageID: messageID,
            action: .editPromptAndResubmit(sourceUserMessageID: MessageID(rawValue: "source-user"))
        ))

        guard case let .settled(conversationID) = outcome,
              conversationID == ConversationID(rawValue: "conversation") else {
            return XCTFail("Prompt edit should use the normal authoritative terminal outcome")
        }
        XCTAssertEqual(recorder.count, 1)
    }

    func testGenerationRejectsUnsafeCallerMessageIDsBeforeAnyNetwork() async throws {
        RepositoryURLProtocolStub.handler = { request in
            XCTFail("Unsafe caller message IDs must be rejected before network transport")
            return (Self.response(for: request, status: 500), Data())
        }
        let (repository, _) = try await makeRepository()
        let invalidIDs = [
            "",
            "new",
            "NO_PARENT",
            "00000000-0000-0000-0000-000000000000",
            "local-client-message",
            "LOCAL-client-message",
            "message/id",
            String(repeating: "x", count: 129)
        ]

        for invalidID in invalidIDs {
            do {
                _ = try await repository.send(ChatRequest(
                    profileID: ServerProfileID(rawValue: "profile"),
                    accountID: AccountID(rawValue: "account"),
                    conversation: Conversation(
                        id: ConversationID(rawValue: "conversation"),
                        title: "Test",
                        target: ConversationTarget(endpoint: "agents", agentID: "agent-1")
                    ),
                    text: "Hello",
                    clientMessageID: MessageID(rawValue: invalidID)
                ))
                XCTFail("Expected unsafe message ID to fail closed: \(invalidID)")
            } catch let error as LibreChatProtocolError {
                guard case .encoding = error else {
                    return XCTFail("Expected encoding rejection for \(invalidID), got \(error)")
                }
            }
        }
    }

    func testPromptEditRejectsRawArtifactAndCitationMarkersBeforeGenerationPost() async throws {
        let sourceTexts = [
            "Before\n:::artifact{identifier=\"notes\" type=\"text/plain\" title=\"Notes\"}\nunfinished",
            "Citation \\ue202turn0web0"
        ]

        for sourceText in sourceTexts {
            let recorder = RepositoryRequestRecorder()
            RepositoryURLProtocolStub.handler = { request in
                switch request.url?.path {
                case "/api/convos/conversation":
                    return (
                        Self.response(for: request, status: 200),
                        Data(#"{"conversationId":"conversation","title":"Test","endpoint":"agents","agent_id":"agent-1"}"#.utf8)
                    )
                case "/api/agents/chat/status/conversation":
                    return (
                        Self.response(for: request, status: 200),
                        Data(#"{"active":false,"status":"complete","generationProtocolVersion":2}"#.utf8)
                    )
                case "/api/messages/conversation":
                    let history: [[String: Any]] = [
                        [
                            "messageId": "parent",
                            "conversationId": "conversation",
                            "sender": "Assistant",
                            "text": "Earlier"
                        ],
                        [
                            "messageId": "source-user",
                            "conversationId": "conversation",
                            "parentMessageId": "parent",
                            "sender": "User",
                            "isCreatedByUser": true,
                            "text": sourceText
                        ]
                    ]
                    return (
                        Self.response(for: request, status: 200),
                        try JSONSerialization.data(withJSONObject: history)
                    )
                case "/api/agents/chat/agents":
                    recorder.record(clientRequestID: "unexpected-generation-post")
                    return (Self.response(for: request, status: 500), Data())
                default:
                    XCTFail("Semantic source markers must be rejected before generation transport")
                    return (Self.response(for: request, status: 500), Data())
                }
            }
            let (repository, _) = try await makeRepository()

            do {
                _ = try await repository.send(ChatRequest(
                    profileID: ServerProfileID(rawValue: "profile"),
                    accountID: AccountID(rawValue: "account"),
                    conversation: Conversation(
                        id: ConversationID(rawValue: "conversation"),
                        title: "Test",
                        target: ConversationTarget(endpoint: "agents", agentID: "agent-1")
                    ),
                    text: "Revised",
                    action: .editPromptAndResubmit(sourceUserMessageID: MessageID(rawValue: "source-user"))
                ))
                XCTFail("Prompt source marker should fail closed: \(sourceText)")
            } catch let error as LibreChatProtocolError {
                guard case .unsupported = error else {
                    return XCTFail("Expected unsupported source marker error, got \(error)")
                }
            }
            XCTAssertEqual(recorder.count, 0)
        }
    }

    func testPromptEditRequiresOneExactPrimaryTextCoordinate() async throws {
        RepositoryURLProtocolStub.handler = { request in
            switch request.url?.path {
            case "/api/convos/conversation":
                return (
                    Self.response(for: request, status: 200),
                    Data(#"{"conversationId":"conversation","title":"Test","endpoint":"agents","agent_id":"agent-1"}"#.utf8)
                )
            case "/api/agents/chat/status/conversation":
                return (
                    Self.response(for: request, status: 200),
                    Data(#"{"active":false,"status":"complete","generationProtocolVersion":2}"#.utf8)
                )
            case "/api/messages/conversation":
                let history = #"[{"messageId":"parent","conversationId":"conversation","sender":"Assistant","text":"Earlier"},{"messageId":"source-user","conversationId":"conversation","parentMessageId":"parent","sender":"User","isCreatedByUser":true,"text":"Original","content":[{"type":"text","text":"Original"}]}]"#
                return (Self.response(for: request, status: 200), Data(history.utf8))
            default:
                XCTFail("Ambiguous editable coordinates must be rejected before generation transport")
                return (Self.response(for: request, status: 500), Data())
            }
        }
        let (repository, _) = try await makeRepository()

        do {
            _ = try await repository.send(ChatRequest(
                profileID: ServerProfileID(rawValue: "profile"),
                accountID: AccountID(rawValue: "account"),
                conversation: Conversation(
                    id: ConversationID(rawValue: "conversation"),
                    title: "Test",
                    target: ConversationTarget(endpoint: "agents", agentID: "agent-1")
                ),
                text: "Revised",
                action: .editPromptAndResubmit(sourceUserMessageID: MessageID(rawValue: "source-user"))
            ))
            XCTFail("Multiple editable coordinates must fail closed")
        } catch let error as LibreChatProtocolError {
            guard case .unsupported = error else {
                return XCTFail("Expected unsupported coordinate error, got \(error)")
            }
        }
    }

    func testPromptEditRejectsUnsupportedSourceBeforeGenerationPost() async throws {
        RepositoryURLProtocolStub.handler = { request in
            switch request.url?.path {
            case "/api/convos/conversation":
                return (
                    Self.response(for: request, status: 200),
                    Data(#"{"conversationId":"conversation","title":"Test","endpoint":"agents","agent_id":"agent-1"}"#.utf8)
                )
            case "/api/messages/conversation":
                let history = #"[{"messageId":"parent","conversationId":"conversation","sender":"Assistant","text":"Earlier"},{"messageId":"source-user","conversationId":"conversation","parentMessageId":"parent","sender":"User","isCreatedByUser":true,"text":"With file","files":[{"file_id":"file-1","filename":"brief.pdf"}]}]"#
                return (Self.response(for: request, status: 200), Data(history.utf8))
            case "/api/agents/chat/status/conversation":
                return (
                    Self.response(for: request, status: 200),
                    Data(#"{"active":false,"status":"complete","generationProtocolVersion":2}"#.utf8)
                )
            default:
                XCTFail("Unsupported source must be rejected before generation transport")
                return (Self.response(for: request, status: 500), Data())
            }
        }
        let (repository, _) = try await makeRepository()

        do {
            _ = try await repository.send(ChatRequest(
                profileID: ServerProfileID(rawValue: "profile"),
                accountID: AccountID(rawValue: "account"),
                conversation: Conversation(
                    id: ConversationID(rawValue: "conversation"),
                    title: "Test",
                    target: ConversationTarget(endpoint: "agents", agentID: "agent-1")
                ),
                text: "Revised",
                action: .editPromptAndResubmit(sourceUserMessageID: MessageID(rawValue: "source-user"))
            ))
            XCTFail("Attachment-bearing prompt should fail closed")
        } catch let error as LibreChatProtocolError {
            guard case .unsupported = error else {
                return XCTFail("Expected unsupported source error, got \(error)")
            }
        }
    }

    func testPromptEditRejectsReplaySkillsAndQuotesBeforeGenerationPost() async throws {
        RepositoryURLProtocolStub.handler = { request in
            switch request.url?.path {
            case "/api/convos/conversation":
                return (
                    Self.response(for: request, status: 200),
                    Data(#"{"conversationId":"conversation","title":"Test","endpoint":"agents","agent_id":"agent-1"}"#.utf8)
                )
            case "/api/agents/chat/status/conversation":
                return (
                    Self.response(for: request, status: 200),
                    Data(#"{"active":false,"status":"complete","generationProtocolVersion":2}"#.utf8)
                )
            case "/api/messages/conversation":
                let history = #"[{"messageId":"parent","conversationId":"conversation","sender":"Assistant","text":"Earlier"},{"messageId":"source-user","conversationId":"conversation","parentMessageId":"parent","sender":"User","isCreatedByUser":true,"text":"Original","manualSkills":["skill-a"],"quotes":["quote-a"]}]"#
                return (Self.response(for: request, status: 200), Data(history.utf8))
            default:
                XCTFail("Replay metadata must be rejected before generation transport")
                return (Self.response(for: request, status: 500), Data())
            }
        }
        let (repository, _) = try await makeRepository()

        do {
            _ = try await repository.send(ChatRequest(
                profileID: ServerProfileID(rawValue: "profile"),
                accountID: AccountID(rawValue: "account"),
                conversation: Conversation(
                    id: ConversationID(rawValue: "conversation"),
                    title: "Test",
                    target: ConversationTarget(endpoint: "agents", agentID: "agent-1")
                ),
                text: "Revised",
                action: .editPromptAndResubmit(sourceUserMessageID: MessageID(rawValue: "source-user"))
            ))
            XCTFail("Prompt edit with replay skills/quotes must fail closed")
        } catch let error as LibreChatProtocolError {
            guard case .unsupported = error else {
                return XCTFail("Expected unsupported replay metadata error, got \(error)")
            }
        }
    }

    func testPromptEditRejectsFreshAttachmentsBeforeHistoryFetch() async throws {
        RepositoryURLProtocolStub.handler = { request in
            switch request.url?.path {
            case "/api/convos/conversation":
                return (
                    Self.response(for: request, status: 200),
                    Data(#"{"conversationId":"conversation","title":"Test","endpoint":"agents","agent_id":"agent-1"}"#.utf8)
                )
            default:
                XCTFail("Fresh prompt-edit attachments must be rejected before history or generation transport")
                return (Self.response(for: request, status: 500), Data())
            }
        }
        let (repository, _) = try await makeRepository()

        do {
            _ = try await repository.send(ChatRequest(
                profileID: ServerProfileID(rawValue: "profile"),
                accountID: AccountID(rawValue: "account"),
                conversation: Conversation(
                    id: ConversationID(rawValue: "conversation"),
                    title: "Test",
                    target: ConversationTarget(endpoint: "agents", agentID: "agent-1")
                ),
                text: "Revised",
                attachments: [UploadedFile(id: "file-1", filename: "brief.pdf")],
                action: .editPromptAndResubmit(sourceUserMessageID: MessageID(rawValue: "source-user"))
            ))
            XCTFail("Fresh attachment-bearing prompt edit should fail closed")
        } catch let error as LibreChatProtocolError {
            guard case .unsupported = error else {
                return XCTFail("Expected unsupported source error, got \(error)")
            }
        }
    }

    func testPromptEditRejectsConflictingSourceConfigurationBeforePost() async throws {
        RepositoryURLProtocolStub.handler = { request in
            switch request.url?.path {
            case "/api/convos/conversation":
                return (
                    Self.response(for: request, status: 200),
                    Data(#"{"conversationId":"conversation","title":"Test","endpoint":"agents","agent_id":"agent-1","model":"current-model"}"#.utf8)
                )
            case "/api/agents/chat/status/conversation":
                return (
                    Self.response(for: request, status: 200),
                    Data(#"{"active":false,"status":"complete","generationProtocolVersion":2}"#.utf8)
                )
            case "/api/messages/conversation":
                let history = #"[{"messageId":"parent","conversationId":"conversation","sender":"Assistant","text":"Earlier"},{"messageId":"source-user","conversationId":"conversation","parentMessageId":"parent","sender":"User","isCreatedByUser":true,"endpoint":"other-endpoint","model":"other-model","text":"Original"}]"#
                return (Self.response(for: request, status: 200), Data(history.utf8))
            default:
                XCTFail("Conflicting source configuration must be rejected before generation transport")
                return (Self.response(for: request, status: 500), Data())
            }
        }
        let (repository, _) = try await makeRepository()

        do {
            _ = try await repository.send(ChatRequest(
                profileID: ServerProfileID(rawValue: "profile"),
                accountID: AccountID(rawValue: "account"),
                conversation: Conversation(
                    id: ConversationID(rawValue: "conversation"),
                    title: "Test",
                    model: "current-model",
                    target: ConversationTarget(endpoint: "agents", model: "current-model", agentID: "agent-1")
                ),
                text: "Revised",
                action: .editPromptAndResubmit(sourceUserMessageID: MessageID(rawValue: "source-user"))
            ))
            XCTFail("Conflicting source configuration should fail closed")
        } catch let error as LibreChatProtocolError {
            guard case .unsupported = error else {
                return XCTFail("Expected unsupported source configuration error, got \(error)")
            }
        }
    }

    /// Right after a start the protocol is not known yet. The server is asked,
    /// and nothing is sent unless it answers with version 2.
    func testPromptEditIsNotSentToAServerWithoutResumableV2() async throws {
        for (statusCode, status) in [
            (200, #"{"active":false,"status":"complete"}"#),
            (200, #"{"active":false,"status":"complete","generationProtocolVersion":1}"#),
            (404, #"{"message":"Endpoint not found"}"#)
        ] {
            RepositoryURLProtocolStub.handler = { request in
                switch request.url?.path {
                case "/api/convos/conversation":
                    return (
                        Self.response(for: request, status: 200),
                        Data(#"{"conversationId":"conversation","title":"Test","endpoint":"agents","agent_id":"agent-1"}"#.utf8)
                    )
                case "/api/agents/chat/status/conversation":
                    return (Self.response(for: request, status: statusCode), Data(status.utf8))
                default:
                    XCTFail("An unproven protocol must stop before anything is sent")
                    return (Self.response(for: request, status: 500), Data())
                }
            }
            let (repository, _) = try await makeRepository(
                capabilities: ServerCapabilities(generation: .unknown)
            )

            do {
                _ = try await repository.send(ChatRequest(
                    profileID: ServerProfileID(rawValue: "profile"),
                    accountID: AccountID(rawValue: "account"),
                    conversation: Conversation(
                        id: ConversationID(rawValue: "conversation"),
                        title: "Test",
                        target: ConversationTarget(endpoint: "agents", agentID: "agent-1")
                    ),
                    text: "Revised",
                    action: .editPromptAndResubmit(sourceUserMessageID: MessageID(rawValue: "source-user"))
                ))
                XCTFail("Unknown capability must fail closed")
            } catch let error as LibreChatProtocolError {
                guard case let .unsupported(reason) = error else {
                    return XCTFail("Expected unsupported capability error, got \(error)")
                }
                XCTAssertTrue(reason.contains("too old"), reason)
            }
        }
    }

    func testPromptEditRequiresAuthoritativeIdleV2Status() async throws {
        for statusCode in [200, 500, 401] {
            RepositoryURLProtocolStub.handler = { request in
                switch request.url?.path {
                case "/api/convos/conversation":
                    return (
                        Self.response(for: request, status: 200),
                        Data(#"{"conversationId":"conversation","title":"Test","endpoint":"agents","agent_id":"agent-1"}"#.utf8)
                    )
                case "/api/agents/chat/status/conversation":
                    if statusCode == 200 {
                        return (
                            Self.response(for: request, status: 200),
                            Data(#"{"active":true,"status":"requires_action","streamId":"conversation","createdAt":1000,"generationProtocolVersion":2}"#.utf8)
                        )
                    }
                    return (Self.response(for: request, status: statusCode), Data())
                case "/api/auth/refresh":
                    return (Self.response(for: request, status: 401), Data())
                default:
                    XCTFail("Prompt edit status preflight must prevent history and generation transport")
                    return (Self.response(for: request, status: 500), Data())
                }
            }
            let (repository, _) = try await makeRepository()
            do {
                _ = try await repository.send(ChatRequest(
                    profileID: ServerProfileID(rawValue: "profile"),
                    accountID: AccountID(rawValue: "account"),
                    conversation: Conversation(
                        id: ConversationID(rawValue: "conversation"),
                        title: "Test",
                        target: ConversationTarget(endpoint: "agents", agentID: "agent-1")
                    ),
                    text: "Revised",
                    action: .editPromptAndResubmit(sourceUserMessageID: MessageID(rawValue: "source-user"))
                ))
                XCTFail("Prompt edit must fail closed for status (statusCode)")
            } catch {
                // Both an active status and an unavailable/unauthorized
                // status are intentionally non-actionable.
            }
        }
    }

    func testPromptEditRejectsInvalidGraphAndActiveGeneration() async throws {
        let dependencies = try AppDependencies(inMemory: true)
        let handle = GenerationHandle(
            profileID: ServerProfileID(rawValue: "profile"),
            accountID: AccountID(rawValue: "account"),
            clientRequestID: UUID(),
            streamID: "conversation",
            conversationID: ConversationID(rawValue: "conversation"),
            generationCreatedAt: 1000,
            protocolVersion: 2
        )
        try await dependencies.cache.save(GenerationSnapshot(handle: handle, state: .streaming))
        RepositoryURLProtocolStub.handler = { request in
            switch request.url?.path {
            case "/api/convos/conversation":
                return (
                    Self.response(for: request, status: 200),
                    Data(#"{"conversationId":"conversation","title":"Test","endpoint":"agents","agent_id":"agent-1"}"#.utf8)
                )
            default:
                XCTFail("Active generation should be rejected before history or start transport")
                return (Self.response(for: request, status: 500), Data())
            }
        }
        let (repository, _) = try await makeRepository(dependencies: dependencies)

        do {
            _ = try await repository.send(ChatRequest(
                profileID: ServerProfileID(rawValue: "profile"),
                accountID: AccountID(rawValue: "account"),
                conversation: Conversation(
                    id: ConversationID(rawValue: "conversation"),
                    title: "Test",
                    target: ConversationTarget(endpoint: "agents", agentID: "agent-1")
                ),
                text: "Revised",
                action: .editPromptAndResubmit(sourceUserMessageID: MessageID(rawValue: "source-user"))
            ))
            XCTFail("Active generation should block prompt edit")
        } catch let error as LibreChatProtocolError {
            guard case .unsupported = error else {
                return XCTFail("Expected active-generation error, got \(error)")
            }
        }
    }
}
