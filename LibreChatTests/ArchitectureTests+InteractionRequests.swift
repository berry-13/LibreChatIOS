import LibreChatDomain
import LibreChatProtocol
import XCTest
@testable import LibreChat

extension ArchitectureTests {
    func testBatchedQuestionResponsePostsExactAnswerMap() async throws {
        RepositoryURLProtocolStub.handler = { request in
            switch request.url?.path {
            case "/api/convos/conversation":
                let body = #"{"conversationId":"conversation","title":"Test","endpoint":"agents","agent_id":"agent-1","chatProjectId":"project-1"}"#
                return (Self.response(for: request, status: 200), Data(body.utf8))
            case "/api/agents/chat/resume":
                XCTAssertEqual(request.httpMethod, "POST")
                let body = try Self.bodyData(for: request)
                let object = try XCTUnwrap(
                    JSONSerialization.jsonObject(with: body) as? [String: Any]
                )
                XCTAssertNil(object["answer"])
                XCTAssertEqual(
                    object["answers"] as? [String: String],
                    ["environment": "staging", "window": "7d"]
                )
                XCTAssertEqual(object["actionId"] as? String, "question-batch")
                let response = #"{"streamId":"conversation","conversationId":"conversation","status":"resuming","generationProtocolVersion":2}"#
                return (Self.response(for: request, status: 200), Data(response.utf8))
            default:
                XCTFail("Unexpected request: \(request.url?.absoluteString ?? "nil")")
                return (Self.response(for: request, status: 404), Data())
            }
        }
        let (repository, handle) = try await makeRepository()
        let question = UserQuestion(
            id: "question-batch",
            prompt: "Where and when?",
            questionIDs: ["environment", "window"]
        )

        _ = try await repository.respond(
            to: .userQuestion(question),
            handle: handle,
            toolResolutions: nil,
            answer: nil,
            batchAnswers: ["environment": "staging", "window": "7d"]
        )
    }

    func testDuplicateQuestionBatchIdentitiesPerformNoNetworkRequests() async throws {
        RepositoryURLProtocolStub.handler = { request in
            XCTFail(
                "Duplicate question identities must be rejected before any network request: "
                    + (request.url?.path ?? "nil")
            )
            return (Self.response(for: request, status: 500), Data())
        }
        let (repository, handle) = try await makeRepository()
        let duplicate = UserQuestion(
            id: "question-batch",
            prompt: "Where and when?",
            questionIDs: ["environment", "environment"],
            items: [
                UserQuestionItem(id: "environment", prompt: "Environment?"),
                UserQuestionItem(id: "environment", prompt: "Again?"),
            ]
        )

        await assertUnsupported {
            _ = try await repository.respond(
                to: .userQuestion(duplicate),
                handle: handle,
                toolResolutions: nil,
                answer: nil,
                batchAnswers: ["environment": "staging"]
            )
        }
    }

    func testReorderedUniqueQuestionItemsRemainCompatibleWithAnswerMap() async throws {
        RepositoryURLProtocolStub.handler = { request in
            switch request.url?.path {
            case "/api/convos/conversation":
                let body = #"{"conversationId":"conversation","title":"Test","endpoint":"agents","agent_id":"agent-1"}"#
                return (Self.response(for: request, status: 200), Data(body.utf8))
            case "/api/agents/chat/resume":
                let body = try Self.bodyData(for: request)
                let object = try XCTUnwrap(
                    JSONSerialization.jsonObject(with: body) as? [String: Any]
                )
                XCTAssertEqual(
                    object["answers"] as? [String: String],
                    ["environment": "staging", "window": "7d"]
                )
                let response = #"{"streamId":"conversation","conversationId":"conversation","status":"resuming","generationProtocolVersion":2}"#
                return (Self.response(for: request, status: 200), Data(response.utf8))
            default:
                XCTFail("Unexpected request: \(request.url?.absoluteString ?? "nil")")
                return (Self.response(for: request, status: 404), Data())
            }
        }
        let (repository, handle) = try await makeRepository()
        let reordered = UserQuestion(
            id: "question-batch",
            prompt: "Where and when?",
            questionIDs: ["environment", "window"],
            items: [
                UserQuestionItem(id: "window", prompt: "Window?"),
                UserQuestionItem(id: "environment", prompt: "Environment?"),
            ]
        )

        _ = try await repository.respond(
            to: .userQuestion(reordered),
            handle: handle,
            toolResolutions: nil,
            answer: nil,
            batchAnswers: ["environment": "staging", "window": "7d"]
        )
    }

    func testItemsWithoutQuestionIDsPerformNoNetworkRequests() async throws {
        RepositoryURLProtocolStub.handler = { request in
            XCTFail(
                "Items without batch identities must be rejected before any network request: "
                    + (request.url?.path ?? "nil")
            )
            return (Self.response(for: request, status: 500), Data())
        }
        let (repository, handle) = try await makeRepository()
        let malformed = UserQuestion(
            id: "question-batch",
            prompt: "Where?",
            items: [
                UserQuestionItem(id: "environment", prompt: "Environment?"),
                UserQuestionItem(id: "environment", prompt: "Again?"),
            ]
        )

        await assertUnsupported {
            _ = try await repository.respond(
                to: .userQuestion(malformed),
                handle: handle,
                toolResolutions: nil,
                answer: "staging"
            )
        }
    }

    func testToolApprovalResponsePostsExactGenerationAndGraphFences() async throws {
        RepositoryURLProtocolStub.handler = { request in
            switch request.url?.path {
            case "/api/convos/conversation":
                let body = #"{"conversationId":"conversation","title":"Test","endpoint":"agents","agent_id":"agent-1"}"#
                return (Self.response(for: request, status: 200), Data(body.utf8))
            case "/api/agents/chat/resume":
                XCTAssertEqual(request.httpMethod, "POST")
                XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer token")
                XCTAssertEqual(request.value(forHTTPHeaderField: "X-LibreChat-Generation-Protocol"), "2")
                let object = try XCTUnwrap(
                    JSONSerialization.jsonObject(with: Self.bodyData(for: request)) as? [String: Any]
                )
                XCTAssertEqual(object["conversationId"] as? String, "conversation")
                XCTAssertEqual((object["generationCreatedAt"] as? NSNumber)?.int64Value, 1_000)
                XCTAssertEqual((object["generationProtocolVersion"] as? NSNumber)?.intValue, 2)
                XCTAssertEqual(object["actionId"] as? String, "approval")
                XCTAssertEqual(object["endpoint"] as? String, "agents")
                XCTAssertEqual(object["agent_id"] as? String, "agent-1")
                XCTAssertNil(object["answer"])
                XCTAssertNil(object["answers"])
                let decisions = try XCTUnwrap(object["decisions"] as? [[String: Any]])
                XCTAssertEqual(decisions.count, 2)
                XCTAssertEqual(decisions.map { $0["tool_call_id"] as? String }, ["call-1", "call-2"])
                XCTAssertTrue(decisions.allSatisfy { $0["decision"] as? String == "approve" })
                XCTAssertTrue(decisions.allSatisfy { $0["scope"] as? String == "once" })
                let response = #"{"streamId":"conversation","conversationId":"conversation","status":"resuming","generationProtocolVersion":2}"#
                return (Self.response(for: request, status: 200), Data(response.utf8))
            default:
                XCTFail("Unexpected request: \(request.url?.absoluteString ?? "nil")")
                return (Self.response(for: request, status: 404), Data())
            }
        }
        let (repository, handle) = try await makeRepository()
        let approval = ToolApprovalRequest(id: "approval", items: [
            ToolApprovalItem(
                id: "call-1",
                name: "Write",
                arguments: #"{"path":"a"}"#,
                allowedDecisions: [.approve, .reject]
            ),
            ToolApprovalItem(
                id: "call-2",
                name: "Write",
                arguments: #"{"path":"b"}"#,
                allowedDecisions: [.approve, .reject]
            ),
        ])

        _ = try await repository.respond(
            to: .toolApproval(approval),
            handle: handle,
            toolResolutions: [
                ToolApprovalResolution(toolCallID: "call-1", decision: .approve),
                ToolApprovalResolution(toolCallID: "call-2", decision: .approve),
            ],
            answer: nil
        )
    }

    func testToolApprovalResponsePostsMixedPerCallDecisionsAndRequiredPayloads() async throws {
        RepositoryURLProtocolStub.handler = { request in
            switch request.url?.path {
            case "/api/convos/conversation":
                let body = #"{"conversationId":"conversation","title":"Test","endpoint":"agents","agent_id":"agent-1"}"#
                return (Self.response(for: request, status: 200), Data(body.utf8))
            case "/api/agents/chat/resume":
                let object = try XCTUnwrap(
                    JSONSerialization.jsonObject(with: Self.bodyData(for: request)) as? [String: Any]
                )
                let decisions = try XCTUnwrap(object["decisions"] as? [[String: Any]])
                let decisionsByID = Dictionary(uniqueKeysWithValues: decisions.compactMap { decision in
                    (decision["tool_call_id"] as? String).map { ($0, decision) }
                })

                XCTAssertEqual(decisionsByID["approve"]?["decision"] as? String, "approve")
                XCTAssertEqual(decisionsByID["approve"]?["scope"] as? String, "once")
                XCTAssertNil(decisionsByID["approve"]?["editedArguments"])
                XCTAssertNil(decisionsByID["approve"]?["responseText"])

                XCTAssertEqual(decisionsByID["reject"]?["decision"] as? String, "reject")
                XCTAssertEqual(decisionsByID["reject"]?["reason"] as? String, "Unsafe destination")

                XCTAssertEqual(decisionsByID["respond"]?["decision"] as? String, "respond")
                XCTAssertEqual(decisionsByID["respond"]?["responseText"] as? String, "Use the cached result")

                XCTAssertEqual(decisionsByID["edit"]?["decision"] as? String, "edit")
                let edited = try XCTUnwrap(decisionsByID["edit"]?["editedArguments"] as? [String: Any])
                XCTAssertEqual(edited["path"] as? String, "/safe")
                XCTAssertEqual((edited["limit"] as? NSNumber)?.intValue, 2)

                let response = #"{"streamId":"conversation","conversationId":"conversation","status":"resuming","generationProtocolVersion":2}"#
                return (Self.response(for: request, status: 200), Data(response.utf8))
            default:
                XCTFail("Unexpected request: \(request.url?.absoluteString ?? "nil")")
                return (Self.response(for: request, status: 404), Data())
            }
        }
        let (repository, handle) = try await makeRepository()
        let approval = ToolApprovalRequest(id: "approval", items: [
            ToolApprovalItem(id: "approve", name: "Read", arguments: "{}", allowedDecisions: [.approve]),
            ToolApprovalItem(id: "reject", name: "Write", arguments: "{}", allowedDecisions: [.reject]),
            ToolApprovalItem(id: "edit", name: "Search", arguments: #"{"path":"/"}"#, allowedDecisions: [.edit]),
            ToolApprovalItem(id: "respond", name: "Cache", arguments: "{}", allowedDecisions: [.respond]),
        ])

        _ = try await repository.respond(
            to: .toolApproval(approval),
            handle: handle,
            toolResolutions: [
                ToolApprovalResolution(toolCallID: "approve", decision: .approve),
                ToolApprovalResolution(
                    toolCallID: "reject",
                    decision: .reject,
                    reason: "  Unsafe destination  "
                ),
                ToolApprovalResolution(
                    toolCallID: "edit",
                    decision: .edit,
                    editedArgumentsJSON: #"{"path":"/safe","limit":2}"#
                ),
                ToolApprovalResolution(
                    toolCallID: "respond",
                    decision: .respond,
                    responseText: "  Use the cached result  "
                ),
            ],
            answer: nil
        )
    }

    func testIncompleteAndStructurallyInvalidApprovalBatchesPerformNoNetworkRequests() async throws {
        RepositoryURLProtocolStub.handler = { request in
            XCTFail("Invalid approval input must be rejected before any network request: \(request.url?.path ?? "nil")")
            return (Self.response(for: request, status: 500), Data())
        }
        let (repository, handle) = try await makeRepository()
        let twoCallApproval = ToolApprovalRequest(id: "batch", items: [
            ToolApprovalItem(id: "first", name: "First", arguments: "{}", allowedDecisions: [.approve]),
            ToolApprovalItem(id: "second", name: "Second", arguments: "{}", allowedDecisions: [.reject]),
        ])

        await assertUnsupported {
            _ = try await repository.respond(
                to: .toolApproval(twoCallApproval),
                handle: handle,
                toolResolutions: [ToolApprovalResolution(toolCallID: "first", decision: .approve)],
                answer: nil
            )
        }

        let editApproval = ToolApprovalRequest(id: "edit", items: [
            ToolApprovalItem(id: "edit", name: "Edit", arguments: "{}", allowedDecisions: [.edit]),
        ])
        await assertUnsupported {
            _ = try await repository.respond(
                to: .toolApproval(editApproval),
                handle: handle,
                toolResolutions: [
                    ToolApprovalResolution(
                        toolCallID: "edit",
                        decision: .edit,
                        editedArgumentsJSON: #"["not","an","object"]"#
                    )
                ],
                answer: nil
            )
        }

        let respondApproval = ToolApprovalRequest(id: "respond", items: [
            ToolApprovalItem(id: "respond", name: "Respond", arguments: "{}", allowedDecisions: [.respond]),
        ])
        await assertUnsupported {
            _ = try await repository.respond(
                to: .toolApproval(respondApproval),
                handle: handle,
                toolResolutions: [
                    ToolApprovalResolution(toolCallID: "respond", decision: .respond, responseText: "   ")
                ],
                answer: nil
            )
        }
    }

    func testGenerationMutationsRejectForeignOwnershipBeforeAnyNetworkRequest() async throws {
        RepositoryURLProtocolStub.handler = { request in
            XCTFail("A foreign generation handle must not reach the server: \(request.url?.path ?? "nil")")
            return (Self.response(for: request, status: 500), Data())
        }
        let (repository, handle) = try await makeRepository()
        let foreign = GenerationHandle(
            profileID: ServerProfileID(rawValue: "other-profile"),
            accountID: handle.accountID,
            clientRequestID: handle.clientRequestID,
            streamID: handle.streamID,
            conversationID: handle.conversationID,
            generationCreatedAt: handle.generationCreatedAt,
            protocolVersion: handle.protocolVersion
        )

        do {
            _ = try await repository.respond(
                to: .userQuestion(UserQuestion(id: "question", prompt: "Continue?")),
                handle: foreign,
                toolResolutions: nil,
                answer: "Yes"
            )
            XCTFail("Expected foreign ownership to fail closed")
        } catch let error as LibreChatProtocolError {
            guard case .unsupported = error else {
                return XCTFail("Expected an ownership error, got \(error)")
            }
        }

        do {
            try await repository.stop(foreign)
            XCTFail("Expected foreign stop ownership to fail closed")
        } catch let error as LibreChatProtocolError {
            guard case .unsupported = error else {
                return XCTFail("Expected an ownership error, got \(error)")
            }
        }

        let stream = await repository.snapshots(for: foreign)
        do {
            for try await _ in stream {}
            XCTFail("Expected a foreign stream attachment to fail closed")
        } catch let error as LibreChatProtocolError {
            guard case .unsupported = error else {
                return XCTFail("Expected an ownership error, got \(error)")
            }
        }
    }

    func testInteractionResponseRequiresAnExactProtocolAcknowledgement() async throws {
        let recorder = RepositoryRequestRecorder()
        RepositoryURLProtocolStub.handler = { request in
            switch request.url?.path {
            case "/api/convos/conversation":
                let body = #"{"conversationId":"conversation","title":"Test","endpoint":"agents","agent_id":"agent-1"}"#
                return (Self.response(for: request, status: 200), Data(body.utf8))
            case "/api/agents/chat/resume":
                recorder.record(clientRequestID: "resume")
                let response = #"{"streamId":"conversation","conversationId":"conversation","status":"resuming"}"#
                return (Self.response(for: request, status: 200), Data(response.utf8))
            default:
                XCTFail("Unexpected request: \(request.url?.absoluteString ?? "nil")")
                return (Self.response(for: request, status: 404), Data())
            }
        }
        let (repository, handle) = try await makeRepository()

        do {
            _ = try await repository.respond(
                to: .userQuestion(UserQuestion(id: "question", prompt: "Continue?")),
                handle: handle,
                toolResolutions: nil,
                answer: "Yes"
            )
            XCTFail("A protocol-less resume acknowledgement must fail closed")
        } catch let error as PendingInteractionResponseError {
            XCTAssertEqual(error, .postDispatch(.invalidResponse))
            XCTAssertFalse(error.isSafeToRetryPendingInteraction)
        }
        XCTAssertEqual(recorder.count, 1, "A malformed acknowledgement must not trigger a blind POST retry")
    }

    func testQuestionAnswerLengthUsesServerUTF16Semantics() async throws {
        RepositoryURLProtocolStub.handler = { request in
            XCTFail("An oversized answer must be rejected before any network request: \(request.url?.path ?? "nil")")
            return (Self.response(for: request, status: 500), Data())
        }
        let (repository, handle) = try await makeRepository()
        let question = UserQuestion(id: "question", prompt: "Say something")

        do {
            _ = try await repository.respond(
                to: .userQuestion(question),
                handle: handle,
                toolResolutions: nil,
                answer: String(repeating: "🙂", count: 8_001)
            )
            XCTFail("Expected the 16,000 UTF-16 unit server limit to be enforced")
        } catch let error as LibreChatProtocolError {
            guard case .unsupported = error else {
                return XCTFail("Expected a local unsupported-input error, got \(error)")
            }
        }
    }

    func testPendingInteractionIdentityResetsOnlyWhenAuthoritativePayloadChanges() {
        let handle = GenerationHandle(
            profileID: ServerProfileID(rawValue: "profile"),
            accountID: AccountID(rawValue: "account"),
            clientRequestID: UUID(),
            streamID: "conversation",
            conversationID: ConversationID(rawValue: "conversation"),
            generationCreatedAt: 2_000,
            protocolVersion: 2
        )
        let unchanged = PendingInteraction.userQuestion(
            UserQuestion(id: "question", prompt: "Continue?", detail: "Choose one")
        )
        let changed = PendingInteraction.userQuestion(
            UserQuestion(id: "question", prompt: "Continue with which account?", detail: "Choose one")
        )

        XCTAssertEqual(
            PendingInteractionIdentity(handle: handle, interaction: unchanged),
            PendingInteractionIdentity(handle: handle, interaction: unchanged)
        )
        XCTAssertNotEqual(
            PendingInteractionIdentity(handle: handle, interaction: unchanged),
            PendingInteractionIdentity(handle: handle, interaction: changed),
            "A reused action ID with a changed authoritative payload must reset editor state"
        )
    }
}
