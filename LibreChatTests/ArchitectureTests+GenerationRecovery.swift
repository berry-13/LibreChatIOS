import LibreChatDomain
import LibreChatProtocol
import XCTest
@testable import LibreChat

extension ArchitectureTests {
    func testPredecessorMismatchHandsOffOnlyToTheExactProvenWinner() async throws {
        RepositoryURLProtocolStub.handler = { request in
            switch request.url?.path {
            case "/api/convos/conversation":
                let body = #"{"conversationId":"conversation","title":"Test","endpoint":"agents","agent_id":"agent-1"}"#
                return (Self.response(for: request, status: 200), Data(body.utf8))
            case "/api/messages/conversation":
                return (Self.response(for: request, status: 200), Data("[]".utf8))
            case "/api/agents/chat/agents":
                let body = #"{"status":"predecessor_mismatch","code":"GENERATION_PREDECESSOR_MISMATCH","error":"A newer generation exists","streamId":"conversation","conversationId":"conversation","generationCreatedAt":2000,"predecessorVerified":true,"active":true,"generationProtocolVersion":2}"#
                return (Self.response(for: request, status: 409), Data(body.utf8))
            case "/api/agents/chat/status/conversation":
                let body = #"{"active":true,"streamId":"conversation","status":"running","createdAt":2000,"generationProtocolVersion":2}"#
                return (Self.response(for: request, status: 200), Data(body.utf8))
            default:
                XCTFail("Unexpected request: \(request.url?.absoluteString ?? "nil")")
                return (Self.response(for: request, status: 404), Data())
            }
        }
        let (repository, _) = try await makeRepository()
        let conversation = Conversation(
            id: ConversationID(rawValue: "conversation"),
            title: "Test",
            target: ConversationTarget(endpoint: "agents", agentID: "agent-1")
        )

        let outcome = try await repository.send(ChatRequest(
            profileID: ServerProfileID(rawValue: "profile"),
            accountID: AccountID(rawValue: "account"),
            conversation: conversation,
            text: "Do not replace the newer run",
            expectedPredecessorCreatedAt: 1_000
        ))
        guard case let .handoff(handle) = outcome else {
            return XCTFail("Only an exact independently-proven winner may be handed off")
        }
        XCTAssertEqual(handle.streamID, "conversation")
        XCTAssertEqual(handle.generationCreatedAt, 2_000)
        XCTAssertNotEqual(handle.clientRequestID.uuidString, "")
    }

    func testReplacedReceiptHandsOffWithoutReusingLosingClientRequestID() async throws {
        let recorder = RepositoryRequestRecorder()
        RepositoryURLProtocolStub.handler = { request in
            switch request.url?.path {
            case "/api/convos/conversation":
                let body = #"{"conversationId":"conversation","title":"Test","endpoint":"agents","agent_id":"agent-1"}"#
                return (Self.response(for: request, status: 200), Data(body.utf8))
            case "/api/messages/conversation":
                return (Self.response(for: request, status: 200), Data("[]".utf8))
            case "/api/agents/chat/agents":
                let object = try XCTUnwrap(
                    JSONSerialization.jsonObject(with: Self.bodyData(for: request)) as? [String: Any]
                )
                recorder.record(clientRequestID: object["clientRequestId"] as? String)
                let body = #"{"status":"replaced","streamId":"conversation","conversationId":"conversation","generationCreatedAt":2000,"generationProtocolVersion":2}"#
                return (Self.response(for: request, status: 200), Data(body.utf8))
            case "/api/agents/chat/status/conversation":
                let body = #"{"active":true,"streamId":"conversation","status":"running","createdAt":2000,"generationProtocolVersion":2}"#
                return (Self.response(for: request, status: 200), Data(body.utf8))
            default:
                XCTFail("Unexpected request: \(request.url?.absoluteString ?? "nil")")
                return (Self.response(for: request, status: 404), Data())
            }
        }
        let (repository, _) = try await makeRepository()
        let conversation = Conversation(
            id: ConversationID(rawValue: "conversation"),
            title: "Test",
            target: ConversationTarget(endpoint: "agents", agentID: "agent-1")
        )

        let outcome = try await repository.send(ChatRequest(
            profileID: ServerProfileID(rawValue: "profile"),
            accountID: AccountID(rawValue: "account"),
            conversation: conversation,
            text: "Do not attach this older submission"
        ))
        guard case let .handoff(handle) = outcome else {
            return XCTFail("A proven replacement must remain distinct from a successful original send")
        }
        XCTAssertNotEqual(handle.clientRequestID.uuidString, try XCTUnwrap(recorder.uniqueClientRequestIDs.first))
        XCTAssertEqual(handle.generationCreatedAt, 2_000)
    }

    func testPredecessorMismatchRejectsSameEpochOrInactiveWinnerProof() async throws {
        let proofBodies = [
            #"{"active":true,"streamId":"conversation","status":"running","createdAt":1000,"generationProtocolVersion":2}"#,
            #"{"active":false,"streamId":"conversation","status":"complete","createdAt":2000,"generationProtocolVersion":2}"#,
            #"{"active":true,"streamId":"conversation","status":"running","createdAt":2000,"generationProtocolVersion":3}"#,
            #"{"active":true,"streamId":"conversation","status":"running","generationProtocolVersion":2}"#
        ]
        for proof in proofBodies {
            RepositoryURLProtocolStub.handler = { request in
                switch request.url?.path {
                case "/api/convos/conversation":
                    return (Self.response(for: request, status: 200), Data(#"{"conversationId":"conversation","title":"Test","endpoint":"agents","agent_id":"agent-1"}"#.utf8))
                case "/api/messages/conversation":
                    return (Self.response(for: request, status: 200), Data("[]".utf8))
                case "/api/agents/chat/agents":
                    return (Self.response(for: request, status: 409), Data(#"{"status":"predecessor_mismatch","streamId":"conversation","conversationId":"conversation","generationCreatedAt":2000,"generationProtocolVersion":2}"#.utf8))
                case "/api/agents/chat/status/conversation":
                    return (Self.response(for: request, status: 200), Data(proof.utf8))
                default:
                    return (Self.response(for: request, status: 404), Data())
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
                    text: "Do not attach without exact proof",
                    expectedPredecessorCreatedAt: 1_000
                ))
                XCTFail("Malformed, same-epoch, or inactive winner proof must fail closed")
            } catch let LibreChatProtocolError.generationConflict(details) {
                XCTAssertEqual(details.status, "predecessor_mismatch")
            }
        }
    }

    func testReplacementProofUnauthorizedExpiresTheSessionInsteadOfBecomingAConflict() async throws {
        RepositoryURLProtocolStub.handler = { request in
            switch request.url?.path {
            case "/api/convos/conversation":
                let body = #"{"conversationId":"conversation","title":"Test","endpoint":"agents","agent_id":"agent-1"}"#
                return (Self.response(for: request, status: 200), Data(body.utf8))
            case "/api/messages/conversation":
                return (Self.response(for: request, status: 200), Data("[]".utf8))
            case "/api/agents/chat/agents":
                let body = #"{"status":"replaced","streamId":"conversation","conversationId":"conversation","generationCreatedAt":2000,"generationProtocolVersion":2}"#
                return (Self.response(for: request, status: 200), Data(body.utf8))
            case "/api/agents/chat/status/conversation", "/api/auth/refresh":
                return (Self.response(for: request, status: 401), Data())
            default:
                XCTFail("Unexpected request: \(request.url?.absoluteString ?? "nil")")
                return (Self.response(for: request, status: 404), Data())
            }
        }
        let (repository, _) = try await makeRepository()
        let conversation = Conversation(
            id: ConversationID(rawValue: "conversation"),
            title: "Test",
            target: ConversationTarget(endpoint: "agents", agentID: "agent-1")
        )

        do {
            _ = try await repository.send(ChatRequest(
                profileID: ServerProfileID(rawValue: "profile"),
                accountID: AccountID(rawValue: "account"),
                conversation: conversation,
                text: "Do not hide an expired session"
            ))
            XCTFail("Expected status-proof authorization failure")
        } catch let error as LibreChatProtocolError {
            XCTAssertEqual(error, .unauthorized)
        }
    }

    func testActiveReconciliationRejectsUnfencedStatusBeforeApplyingItsContent() async throws {
        RepositoryURLProtocolStub.handler = { request in
            XCTAssertEqual(request.url?.path, "/api/agents/chat/status/conversation")
            let body = #"{"active":true,"streamId":"other-stream","status":"running","createdAt":1000,"generationProtocolVersion":2,"resumeState":{"aggregatedContent":"foreign"}}"#
            return (Self.response(for: request, status: 200), Data(body.utf8))
        }
        let (repository, handle) = try await makeRepository()

        do {
            _ = try await repository.reconcile(handle)
            XCTFail("An active status for another stream must not update this generation")
        } catch let error as LibreChatProtocolError {
            XCTAssertEqual(error, .invalidResponse)
        }
    }

    func testActiveReconciliationMarksOnlyVerifiedDifferentEpochSuperseded() async throws {
        RepositoryURLProtocolStub.handler = { request in
            XCTAssertEqual(request.url?.path, "/api/agents/chat/status/conversation")
            let body = #"{"active":true,"streamId":"conversation","status":"running","createdAt":2000,"generationProtocolVersion":2,"resumeState":{"aggregatedContent":"new epoch"}}"#
            return (Self.response(for: request, status: 200), Data(body.utf8))
        }
        let (repository, handle) = try await makeRepository()

        let snapshot = try await repository.reconcile(handle)

        XCTAssertEqual(snapshot.state, .superseded)
        XCTAssertNil(snapshot.response)
    }

    func testActiveReconciliationRequiresEveryEpochProofCoordinate() async throws {
        let invalidBodies = [
            #"{"active":true,"streamId":"conversation","status":"running","generationProtocolVersion":2}"#,
            #"{"active":true,"streamId":"conversation","status":"running","createdAt":1000}"#,
            #"{"active":true,"streamId":"conversation","status":"running","createdAt":1000,"generationProtocolVersion":3}"#
        ]

        for body in invalidBodies {
            RepositoryURLProtocolStub.handler = { request in
                XCTAssertEqual(request.url?.path, "/api/agents/chat/status/conversation")
                return (Self.response(for: request, status: 200), Data(body.utf8))
            }
            let (repository, handle) = try await makeRepository()
            do {
                _ = try await repository.reconcile(handle)
                XCTFail("An active status missing a proof coordinate was accepted: \(body)")
            } catch let error as LibreChatProtocolError {
                XCTAssertEqual(error, .invalidResponse)
            }
        }
    }

    func testServerDiscoveryRecoversGenerationMissingFromLocalCheckpoints() async throws {
        RepositoryURLProtocolStub.handler = { request in
            switch request.url?.path {
            case "/api/agents/chat/active":
                XCTAssertEqual(request.value(forHTTPHeaderField: "X-LibreChat-Generation-Protocol"), "2")
                return (
                    Self.response(for: request, status: 200),
                    Data(#"{"activeJobIds":["conversation","conversation"]}"#.utf8)
                )
            case "/api/agents/chat/status/conversation":
                let body = #"{"active":true,"streamId":"conversation","status":"running","createdAt":2000,"generationProtocolVersion":2,"resumeState":{"aggregatedContent":[{"type":"text","text":"Recovered from the server"}]}}"#
                return (Self.response(for: request, status: 200), Data(body.utf8))
            default:
                XCTFail("Unexpected request: \(request.url?.absoluteString ?? "nil")")
                return (Self.response(for: request, status: 404), Data())
            }
        }
        let (repository, _) = try await makeRepository()

        let recovered = try await repository.recoverActiveGenerations()

        XCTAssertEqual(recovered.count, 1)
        let snapshot = try XCTUnwrap(recovered.first)
        XCTAssertEqual(snapshot.handle.streamID, "conversation")
        XCTAssertEqual(snapshot.handle.conversationID, ConversationID(rawValue: "conversation"))
        XCTAssertEqual(snapshot.handle.generationCreatedAt, 2_000)
        XCTAssertEqual(snapshot.handle.protocolVersion, 2)
        XCTAssertEqual(snapshot.state, .reconciling)
        XCTAssertEqual(snapshot.response?.content, [.text("Recovered from the server")])
        let persisted = try await repository.recoverableGenerations()
        XCTAssertEqual(persisted.map(\.handle), [snapshot.handle])
    }

    func testServerDiscoveryRejectsMismatchedGenerationIdentity() async throws {
        RepositoryURLProtocolStub.handler = { request in
            switch request.url?.path {
            case "/api/agents/chat/active":
                return (
                    Self.response(for: request, status: 200),
                    Data(#"{"activeJobIds":["conversation"]}"#.utf8)
                )
            case "/api/agents/chat/status/conversation":
                let body = #"{"active":true,"streamId":"different-conversation","status":"running","createdAt":2000,"generationProtocolVersion":2}"#
                return (Self.response(for: request, status: 200), Data(body.utf8))
            default:
                XCTFail("Unexpected request: \(request.url?.absoluteString ?? "nil")")
                return (Self.response(for: request, status: 404), Data())
            }
        }
        let (repository, _) = try await makeRepository()

        let recovered = try await repository.recoverActiveGenerations()

        XCTAssertTrue(recovered.isEmpty)
        let persisted = try await repository.recoverableGenerations()
        XCTAssertTrue(persisted.isEmpty)
    }

    func testAmbiguousNewConversationRecoveryUsesDeterministicServerID() async throws {
        let recorder = AmbiguousStartRecorder()
        let requestID = UUID(uuidString: "00000000-0000-0000-0000-000000000043")!
        let messageID = MessageID(rawValue: "client-message-43")
        RepositoryURLProtocolStub.handler = { request in
            switch request.url?.path {
            case "/api/agents/chat/agents":
                let body = try Self.bodyData(for: request)
                let object = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
                recorder.record(
                    clientRequestID: object["clientRequestId"] as? String,
                    messageID: object["messageId"] as? String
                )
                XCTAssertEqual(object["conversationId"] as? String, "new")
                throw URLError(.networkConnectionLost)
            case let path? where path.hasPrefix("/api/agents/chat/status/"):
                XCTAssertEqual(path, "/api/agents/chat/status/\(try recorder.expectedConversationID())")
                return (
                    Self.response(for: request, status: 200),
                    Data(#"{"active":false,"status":"complete","generationProtocolVersion":2}"#.utf8)
                )
            case let path? where path.hasPrefix("/api/messages/"):
                let conversationID = try recorder.expectedConversationID()
                XCTAssertEqual(path, "/api/messages/\(conversationID)")
                let messageID = try recorder.messageID()
                let body = #"[{"messageId":"\#(messageID)","conversationId":"\#(conversationID)","sender":"User","isCreatedByUser":true,"text":"Hello"}]"#
                return (Self.response(for: request, status: 200), Data(body.utf8))
            default:
                XCTFail("Unexpected request: \(request.url?.absoluteString ?? "nil")")
                return (Self.response(for: request, status: 404), Data())
            }
        }
        let (repository, _) = try await makeRepository()
        let conversation = Conversation(
            id: ConversationID(rawValue: "new"),
            title: "New chat",
            target: ConversationTarget(endpoint: "agents", agentID: "agent-1")
        )

        let outcome = try await repository.send(ChatRequest(
            profileID: ServerProfileID(rawValue: "profile"),
            accountID: AccountID(rawValue: "account"),
            conversation: conversation,
            text: "Hello",
            clientRequestID: requestID,
            clientMessageID: messageID
        ))

        guard case let .settled(conversationID) = outcome else {
            return XCTFail("An exact terminal history match must settle without inventing a stream lease")
        }
        XCTAssertEqual(recorder.attemptCount, 3)
        XCTAssertEqual(recorder.uniqueClientRequestIDs, [requestID.uuidString])
        XCTAssertEqual(recorder.uniqueMessageIDs, [messageID.rawValue])
        XCTAssertEqual(conversationID.rawValue, try recorder.expectedConversationID())
        XCTAssertNotEqual(conversationID.rawValue, "new")
    }

    func testWaitingMessageStopsWhenItsPersonSignsOut() async throws {
        let (repository, attempts) = try await sendWhile { await $0.endSession() }
        XCTAssertEqual(attempts, 1)
        await repository.saveDraft("Mine", conversationID: ConversationID(rawValue: "conversation"), accountID: AccountID(rawValue: "account"))
        let draft = await repository.draft(conversationID: ConversationID(rawValue: "conversation"))
        XCTAssertEqual(draft, "Mine")
    }

    func testWaitingMessageAndDraftStayWithTheirAccount() async throws {
        let (repository, attempts) = try await sendWhile {
            await $0.activate(account: UserAccount(id: AccountID(rawValue: "someone-else")))
        }
        XCTAssertEqual(attempts, 1)
        let chat = ConversationID(rawValue: "conversation")

        await repository.saveDraft("Mine", conversationID: chat, accountID: AccountID(rawValue: "account"))
        let othersDraft = await repository.draft(conversationID: chat)
        XCTAssertEqual(othersDraft, "")
        await repository.saveDraft("Theirs", conversationID: chat, accountID: AccountID(rawValue: "someone-else"))
        let ownDraft = await repository.draft(conversationID: chat)
        XCTAssertEqual(ownDraft, "Theirs")
        await repository.clearDraft(conversationID: chat)
        let clearedDraft = await repository.draft(conversationID: chat)
        XCTAssertEqual(clearedDraft, "")
    }

    /// Sends a message that has to wait, and lets something happen meanwhile.
    private func sendWhile(
        _ change: @escaping @Sendable (LibreChatRepository) async -> Void
    ) async throws -> (LibreChatRepository, Int) {
        let recorder = AmbiguousStartRecorder()
        RepositoryURLProtocolStub.handler = { request in
            XCTAssertEqual(request.url?.path, "/api/agents/chat/agents")
            let object = try XCTUnwrap(
                JSONSerialization.jsonObject(with: Self.bodyData(for: request)) as? [String: Any]
            )
            recorder.record(
                clientRequestID: object["clientRequestId"] as? String,
                messageID: object["messageId"] as? String
            )
            throw URLError(.networkConnectionLost)
        }
        let waiting = WaitingRepository()
        let (repository, _) = try await makeRepository(generationStartSleep: { _ in
            if let repository = await waiting.repository { await change(repository) }
        })
        await waiting.use(repository)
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
            XCTFail("The message belongs to the person before")
        } catch is CancellationError {}
        return (repository, recorder.attemptCount)
    }

    func testAmbiguousNewConversationReattachesOnlyToItsDeterministicActiveRun() async throws {
        let recorder = AmbiguousStartRecorder()
        RepositoryURLProtocolStub.handler = { request in
            switch request.url?.path {
            case "/api/agents/chat/agents":
                let object = try XCTUnwrap(
                    JSONSerialization.jsonObject(with: Self.bodyData(for: request)) as? [String: Any]
                )
                recorder.record(
                    clientRequestID: object["clientRequestId"] as? String,
                    messageID: object["messageId"] as? String
                )
                throw URLError(.networkConnectionLost)
            case let path? where path.hasPrefix("/api/agents/chat/status/"):
                let conversationID = try recorder.expectedConversationID()
                XCTAssertEqual(path, "/api/agents/chat/status/\(conversationID)")
                let body = #"{"active":true,"streamId":"\#(conversationID)","status":"running","createdAt":2000,"generationProtocolVersion":2}"#
                return (Self.response(for: request, status: 200), Data(body.utf8))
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
                id: ConversationID(rawValue: "new"),
                title: "New chat",
                target: ConversationTarget(endpoint: "agents", agentID: "agent-1")
            ),
            text: "Hello"
        ))

        let handle = try XCTUnwrap(outcome.streamingHandle)
        XCTAssertEqual(recorder.attemptCount, 3)
        XCTAssertEqual(handle.conversationID.rawValue, try recorder.expectedConversationID())
        XCTAssertEqual(handle.streamID, handle.conversationID.rawValue)
        XCTAssertEqual(handle.generationCreatedAt, 2_000)
    }

    func testAmbiguousExistingConversationDoesNotAttachAnUnprovenActiveRun() async throws {
        RepositoryURLProtocolStub.handler = { request in
            switch request.url?.path {
            case "/api/convos/conversation":
                let body = #"{"conversationId":"conversation","title":"Test","endpoint":"agents","agent_id":"agent-1"}"#
                return (Self.response(for: request, status: 200), Data(body.utf8))
            case "/api/messages/conversation":
                return (Self.response(for: request, status: 200), Data("[]".utf8))
            case "/api/agents/chat/agents":
                throw URLError(.networkConnectionLost)
            case "/api/agents/chat/status/conversation":
                let body = #"{"active":true,"streamId":"conversation","status":"running","createdAt":2000,"generationProtocolVersion":2}"#
                return (Self.response(for: request, status: 200), Data(body.utf8))
            default:
                XCTFail("Unexpected request: \(request.url?.absoluteString ?? "nil")")
                return (Self.response(for: request, status: 404), Data())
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
                text: "Do not attach this to another run"
            ))
            XCTFail("An existing conversation needs idempotency proof before attaching an active run")
        } catch let error as LibreChatProtocolError {
            guard case .transport = error else {
                return XCTFail("Expected the original ambiguous transport failure, got \(error)")
            }
        }
    }

    func testAmbiguousFailedGenerationDoesNotBecomeCompleted() async throws {
        RepositoryURLProtocolStub.handler = { request in
            switch request.url?.path {
            case "/api/agents/chat/agents":
                throw URLError(.networkConnectionLost)
            case let path? where path.hasPrefix("/api/agents/chat/status/"):
                return (
                    Self.response(for: request, status: 200),
                    Data(#"{"active":false,"status":"error","createdAt":2000,"generationProtocolVersion":2}"#.utf8)
                )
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
                id: ConversationID(rawValue: "new"),
                title: "New chat",
                target: ConversationTarget(endpoint: "agents", agentID: "agent-1")
            ),
            text: "Hello"
        ))
        guard case let .failed(_, failure) = outcome else {
            return XCTFail("An errored terminal receipt must not create a synthetic stream handle")
        }
        XCTAssertEqual(failure.code, "generation_failed")
    }
}

private actor WaitingRepository {
    private(set) var repository: LibreChatRepository?

    func use(_ repository: LibreChatRepository) { self.repository = repository }
}
