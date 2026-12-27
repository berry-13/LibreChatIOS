import LibreChatDomain
import LibreChatProtocol
import XCTest
@testable import LibreChat

extension ArchitectureTests {
    func testResponseRegenerateUsesExactSourceAndTargetWireCoordinates() async throws {
        let requestID = UUID(uuidString: "00000000-0000-0000-0000-000000000043")!
        let recorder = RepositoryRequestRecorder()
        RepositoryURLProtocolStub.handler = { request in
            switch request.url?.path {
            case "/api/convos/conversation":
                return (
                    Self.response(for: request, status: 200),
                    Data(#"{"conversationId":"conversation","title":"Test","endpoint":"agents","agent_id":"agent-1","model":"agent-model"}"#.utf8)
                )
            case "/api/messages/conversation":
                let history = #"""
                [
                  {"messageId":"source-user","conversationId":"conversation","text":"Original prompt","isCreatedByUser":true},
                  {"messageId":"target-assistant__","conversationId":"conversation","parentMessageId":"source-user","text":"","content":[{"type":"think","think":"Let me look that up."},{"type":"tool_call","tool_call":{"id":"call","name":"search","args":"{}","output":"Found","progress":1}},{"type":"text","text":"Previous answer"}],"isCreatedByUser":false,"sender":"Assistant"}
                ]
                """#
                return (Self.response(for: request, status: 200), Data(history.utf8))
            case "/api/agents/chat/status/conversation":
                return (
                    Self.response(for: request, status: 200),
                    Data(#"{"active":false,"status":"complete","createdAt":1000,"generationProtocolVersion":2}"#.utf8)
                )
            case "/api/agents/chat/agents":
                let object = try XCTUnwrap(
                    JSONSerialization.jsonObject(with: Self.bodyData(for: request)) as? [String: Any]
                )
                recorder.record(
                    clientRequestID: object["clientRequestId"] as? String,
                    messageID: object["messageId"] as? String,
                    overrideParentMessageID: object["overrideParentMessageId"] as? String,
                    responseMessageID: object["responseMessageId"] as? String
                )
                XCTAssertEqual(object["clientRequestId"] as? String, requestID.uuidString)
                XCTAssertEqual(object["messageId"] as? String, "source-user")
                XCTAssertEqual(object["parentMessageId"] as? String, "00000000-0000-0000-0000-000000000000")
                XCTAssertEqual(object["overrideParentMessageId"] as? String, "source-user")
                XCTAssertEqual(object["responseMessageId"] as? String, "target-assistant_")
                XCTAssertEqual(object["text"] as? String, "Original prompt")
                XCTAssertEqual(object["isRegenerate"] as? Bool, true)
                XCTAssertEqual(object["isContinued"] as? Bool, false)
                XCTAssertEqual((object["generationProtocolVersion"] as? NSNumber)?.intValue, 2)
                XCTAssertEqual((object["expectedPredecessorCreatedAt"] as? NSNumber)?.int64Value, 1000)
                XCTAssertEqual((object["files"] as? [[String: Any]])?.count, 0)
                XCTAssertEqual(object["manualSkills"] as? [String], [])
                XCTAssertEqual(object["quotes"] as? [String], [])
                if recorder.count == 1 {
                    return (
                        Self.response(for: request, status: 503, headers: ["Retry-After": "0"]),
                        Data(#"{"code":"SERVER_NOT_READY","error":"Retry"}"#.utf8)
                    )
                }
                return (
                    Self.response(for: request, status: 200),
                    Data(#"{"conversationId":"conversation","status":"settled","generationProtocolVersion":2}"#.utf8)
                )
            default:
                XCTFail("Unexpected response-regenerate request: \(request.url?.absoluteString ?? "nil")")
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
            text: "Original prompt",
            clientRequestID: requestID,
            clientMessageID: MessageID(rawValue: "native-response-retry"),
            action: .regenerateResponse(
                sourceUserMessageID: MessageID(rawValue: "source-user"),
                targetAssistantMessageID: MessageID(rawValue: "target-assistant__")
            )
        ))

        guard case let .settled(conversationID) = outcome,
              conversationID == conversation.id else {
            return XCTFail("Response regeneration should use the normal authoritative terminal outcome")
        }
        XCTAssertEqual(recorder.count, 2)
        XCTAssertEqual(recorder.uniqueClientRequestIDs.count, 1)
        XCTAssertEqual(recorder.uniqueMessageIDs.count, 1)
        XCTAssertEqual(recorder.uniqueOverrideParentMessageIDs.count, 1)
        XCTAssertEqual(recorder.uniqueResponseMessageIDs.count, 1)
    }

    /// The server drops a file it no longer has without a word, also from the
    /// question it saves again.
    func testQuestionWithFilesIsOnlyRepeatedWhileTheyAreThere() async throws {
        for isGone in [false, true] {
            let recorder = RepositoryRequestRecorder()
            RepositoryURLProtocolStub.handler = { request in
                switch request.url?.path {
                case "/api/convos/conversation":
                    return (
                        Self.response(for: request, status: 200),
                        Data(#"{"conversationId":"conversation","title":"Test","endpoint":"agents","agent_id":"agent-1"}"#.utf8)
                    )
                case "/api/messages/conversation":
                    let history = #"[{"messageId":"source-user","conversationId":"conversation","text":"Original","files":[{"file_id":"new","filename":"New.pdf"},{"file_id":"old","filename":"Old.pdf"}],"quotes":["A passage"],"isCreatedByUser":true},{"messageId":"target-assistant","conversationId":"conversation","parentMessageId":"source-user","text":"Answer","isCreatedByUser":false}]"#
                    return (Self.response(for: request, status: 200), Data(history.utf8))
                case "/api/agents/chat/status/conversation":
                    return (
                        Self.response(for: request, status: 200),
                        Data(#"{"active":false,"status":"complete","generationProtocolVersion":2}"#.utf8)
                    )
                case "/api/files":
                    // Only the newest files of a large account.
                    return (Self.response(for: request, status: 200), Data(#"[{"file_id":"new","filename":"New.pdf"}]"#.utf8))
                case "/api/files/old/preview":
                    return isGone
                        ? (Self.response(for: request, status: 404), Data(#"{"message":"File not found"}"#.utf8))
                        : (Self.response(for: request, status: 200), Data(#"{"file_id":"old","status":"ready"}"#.utf8))
                case "/api/agents/chat/agents":
                    let object = try XCTUnwrap(
                        JSONSerialization.jsonObject(with: Self.bodyData(for: request)) as? [String: Any]
                    )
                    recorder.record(
                        clientRequestID: object["clientRequestId"] as? String,
                        messageID: object["messageId"] as? String,
                        overrideParentMessageID: nil,
                        responseMessageID: nil
                    )
                    let files = object["files"] as? [[String: Any]]
                    XCTAssertEqual(files?.compactMap { $0["file_id"] as? String }, ["new", "old"])
                    XCTAssertEqual(object["quotes"] as? [String], ["A passage"])
                    return (
                        Self.response(for: request, status: 200),
                        Data(#"{"conversationId":"conversation","status":"settled","generationProtocolVersion":2}"#.utf8)
                    )
                default:
                    XCTFail("Unexpected request: \(request.url?.absoluteString ?? "nil")")
                    return (Self.response(for: request, status: 404), Data())
                }
            }
            let (repository, _) = try await makeRepository()
            let request = ChatRequest(
                profileID: ServerProfileID(rawValue: "profile"),
                accountID: AccountID(rawValue: "account"),
                conversation: Conversation(
                    id: ConversationID(rawValue: "conversation"),
                    title: "Test",
                    target: ConversationTarget(endpoint: "agents", agentID: "agent-1")
                ),
                text: "Original",
                attachments: [.init(id: "new", filename: "New.pdf"), .init(id: "old", filename: "Old.pdf")],
                quotes: ["A passage"],
                action: .regenerateResponse(
                    sourceUserMessageID: MessageID(rawValue: "source-user"),
                    targetAssistantMessageID: MessageID(rawValue: "target-assistant")
                )
            )
            do {
                _ = try await repository.send(request)
                XCTAssertFalse(isGone, "A question whose file is gone must not be sent")
            } catch {
                XCTAssertEqual(error as? MissingQuestionPart, .files(["Old.pdf"]))
            }
            XCTAssertEqual(recorder.count, isGone ? 0 : 1)
        }
    }

    func testResponseRegenerateRejectsAuthoritativeActiveGenerationBeforeHistoryOrPost() async throws {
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
                    Data(#"{"active":true,"status":"running","generationProtocolVersion":2,"streamId":"conversation","createdAt":1001}"#.utf8)
                )
            default:
                XCTFail("An active response regeneration must stop before history or generation transport")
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
                text: "Original",
                action: .regenerateResponse(
                    sourceUserMessageID: MessageID(rawValue: "source-user"),
                    targetAssistantMessageID: MessageID(rawValue: "target-assistant")
                )
            ))
            XCTFail("Active response regeneration must fail closed")
        } catch let error as LibreChatProtocolError {
            guard case .unsupported = error else {
                return XCTFail("Expected unsupported active-generation error, got \(error)")
            }
        }
    }

    func testResponseRegenerateRejectsUnsupportedAuthoritativeGraphAndReplayMetadataBeforePost() async throws {
        let cases: [(String, String)] = [
            ("wrong-parent", #"[{"messageId":"source-user","conversationId":"conversation","text":"Original","isCreatedByUser":true},{"messageId":"target-assistant","conversationId":"conversation","parentMessageId":"other-parent","text":"Answer","isCreatedByUser":false}]"#),
            ("wrong-role", #"[{"messageId":"source-user","conversationId":"conversation","text":"Original","isCreatedByUser":true},{"messageId":"target-assistant","conversationId":"conversation","parentMessageId":"source-user","text":"Answer","isCreatedByUser":true}]"#),
            ("unfinished", #"[{"messageId":"source-user","conversationId":"conversation","text":"Original","unfinished":true,"isCreatedByUser":true},{"messageId":"target-assistant","conversationId":"conversation","parentMessageId":"source-user","text":"Answer","isCreatedByUser":false}]"#),
            ("files", #"[{"messageId":"source-user","conversationId":"conversation","text":"Original","files":[{"file_id":"file-1"}],"isCreatedByUser":true},{"messageId":"target-assistant","conversationId":"conversation","parentMessageId":"source-user","text":"Answer","isCreatedByUser":false}]"#),
            ("replay-metadata", #"[{"messageId":"source-user","conversationId":"conversation","text":"Original","manualSkills":["skill"],"quotes":["quote"],"isCreatedByUser":true},{"messageId":"target-assistant","conversationId":"conversation","parentMessageId":"source-user","text":"Answer","isCreatedByUser":false}]"#),
            ("summary-target", #"[{"messageId":"source-user","conversationId":"conversation","text":"Original","isCreatedByUser":true},{"messageId":"target-assistant","conversationId":"conversation","parentMessageId":"source-user","content":[{"type":"summary","text":"So far","initiatedBy":"user"}],"isCreatedByUser":false}]"#),
            ("endpoint-mismatch", #"[{"messageId":"source-user","conversationId":"conversation","endpoint":"other-endpoint","text":"Original","isCreatedByUser":true},{"messageId":"target-assistant","conversationId":"conversation","parentMessageId":"source-user","text":"Answer","isCreatedByUser":false}]"#)
        ]

        for (label, history) in cases {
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
                    return (Self.response(for: request, status: 200), Data(history.utf8))
                default:
                    XCTFail("\(label) must fail before generation POST")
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
                    text: "Original",
                    action: .regenerateResponse(
                        sourceUserMessageID: MessageID(rawValue: "source-user"),
                        targetAssistantMessageID: MessageID(rawValue: "target-assistant")
                    )
                ))
                XCTFail("Expected response regeneration case to fail closed: \(label)")
            } catch let error as LibreChatProtocolError {
                guard case .unsupported = error else {
                    return XCTFail("Expected unsupported \(label) error, got \(error)")
                }
            }
        }
    }

    func testResponseRegenerateFailsClosedWhenIdleStatusCannotBeVerified() async throws {
        RepositoryURLProtocolStub.handler = { request in
            switch request.url?.path {
            case "/api/convos/conversation":
                return (
                    Self.response(for: request, status: 200),
                    Data(#"{"conversationId":"conversation","title":"Test","endpoint":"agents","agent_id":"agent-1"}"#.utf8)
                )
            case "/api/agents/chat/status/conversation":
                return (
                    Self.response(for: request, status: 503),
                    Data(#"{"error":"status unavailable"}"#.utf8)
                )
            default:
                XCTFail("Status verification failure must prevent history and generation transport")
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
                text: "Original",
                action: .regenerateResponse(
                    sourceUserMessageID: MessageID(rawValue: "source-user"),
                    targetAssistantMessageID: MessageID(rawValue: "target-assistant")
                )
            ))
            XCTFail("Response regeneration must fail closed when status is unavailable")
        } catch let error as LibreChatProtocolError {
            guard case .unsupported = error else {
                return XCTFail("Expected unsupported status error, got \(error)")
            }
        }
    }
}
