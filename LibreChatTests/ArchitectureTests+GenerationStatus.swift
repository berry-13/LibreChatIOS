import LibreChatDomain
import LibreChatProtocol
import XCTest
@testable import LibreChat

extension ArchitectureTests {
    func testOnlyNonterminalGenerationCheckpointsRecover() async throws {
        let dependencies = try AppDependencies(inMemory: true)
        let handle = GenerationHandle(
            profileID: .init(rawValue: "profile"),
            accountID: .init(rawValue: "account"),
            clientRequestID: UUID(),
            streamID: "stream",
            conversationID: .init(rawValue: "conversation"),
            generationCreatedAt: 1,
            protocolVersion: 2
        )
        try await dependencies.cache.save(GenerationSnapshot(handle: handle, state: .streaming))
        let streaming = try await dependencies.cache.recoverableGenerations(profileID: handle.profileID, accountID: handle.accountID)
        XCTAssertEqual(streaming.count, 1)
        try await dependencies.cache.save(GenerationSnapshot(handle: handle, state: .completed))
        let completed = try await dependencies.cache.recoverableGenerations(profileID: handle.profileID, accountID: handle.accountID)
        XCTAssertTrue(completed.isEmpty)
    }

    func testGenerationStatusRestoresStructuredContentAndPendingAction() async throws {
        RepositoryURLProtocolStub.handler = { request in
            XCTAssertEqual(request.url?.path, "/api/agents/chat/status/conversation")
            let body = #"{"active":true,"streamId":"conversation","status":"requires_action","createdAt":1000,"generationProtocolVersion":2,"resumeState":{"aggregatedContent":[{"type":"text","text":"Recovered"},{"type":"think","think":"Reasoning"}]},"pendingAction":{"actionId":"approval-1","payload":{"type":"tool_approval","action_requests":[{"name":"shell","arguments":{},"tool_call_id":"call-1"}],"review_configs":[{"action_name":"shell","tool_call_id":"call-1","allowed_decisions":["approve","reject"]}]}}}"#
            return (Self.response(for: request, status: 200), Data(body.utf8))
        }
        let (repository, handle) = try await makeRepository()

        let snapshot = try await repository.reconcile(handle)

        XCTAssertEqual(snapshot.response?.content, [.text("Recovered"), .reasoning("Reasoning")])
        guard case let .awaitingApproval(.toolApproval(approval)) = snapshot.state else {
            return XCTFail("Expected the status payload to restore its durable approval")
        }
        XCTAssertEqual(approval.id, "approval-1")
        XCTAssertEqual(approval.toolCallIDs, ["call-1"])
    }

    func testInactiveAbortedStatusDoesNotBecomeCompleted() async throws {
        RepositoryURLProtocolStub.handler = { request in
            switch request.url?.path {
            case "/api/agents/chat/status/conversation":
                let body = #"{"active":false,"streamId":"conversation","status":"aborted","createdAt":1000,"generationProtocolVersion":2,"resumeState":{"responseMessageId":"assistant-1","aggregatedContent":[{"type":"text","text":"Partial"}]}}"#
                return (Self.response(for: request, status: 200), Data(body.utf8))
            case "/api/messages/conversation":
                let body = #"[{"messageId":"assistant-1","conversationId":"conversation","sender":"Assistant","isCreatedByUser":false,"content":[{"type":"text","text":"Partial"}]}]"#
                return (Self.response(for: request, status: 200), Data(body.utf8))
            default:
                XCTFail("Unexpected request: \(request.url?.absoluteString ?? "nil")")
                return (Self.response(for: request, status: 404), Data())
            }
        }
        let (repository, handle) = try await makeRepository()

        let snapshot = try await repository.reconcile(handle)

        XCTAssertEqual(snapshot.state, .aborted)
        XCTAssertEqual(snapshot.response?.id, MessageID(rawValue: "assistant-1"))
    }

    func testInactiveStatusSurfacesParkedSteerExactlyOnce() async throws {
        RepositoryURLProtocolStub.handler = { request in
            switch request.url?.path {
            case "/api/agents/chat/status/conversation":
                let body = #"{"active":false,"streamId":"conversation","status":"aborted","createdAt":1000,"generationProtocolVersion":2,"unrecoveredSteers":[{"steerId":"parked-1","clientSteerId":"client-1","text":"Keep these words","preempt":true,"preemptRevision":3}]}"#
                return (Self.response(for: request, status: 200), Data(body.utf8))
            case "/api/messages/conversation":
                return (Self.response(for: request, status: 200), Data("[]".utf8))
            default:
                XCTFail("Unexpected request: \(request.url?.absoluteString ?? "nil")")
                return (Self.response(for: request, status: 404), Data())
            }
        }
        let (repository, handle) = try await makeRepository()

        _ = try await repository.reconcile(handle)
        let snapshot = try await repository.reconcile(handle)

        XCTAssertEqual(snapshot.state, .aborted)
        XCTAssertEqual(snapshot.recoverableSteers.map(\.id), ["parked-1"])
        XCTAssertEqual(snapshot.recoverableSteers.first?.preemptRevision, 3)
    }

    func testTerminalStatusSteerRecoveryIsDurableDeduplicatedAndClearedByExplicitEmptyProjection() async throws {
        let dependencies = try AppDependencies(inMemory: true)
        RepositoryURLProtocolStub.handler = { request in
            switch request.url?.path {
            case "/api/agents/chat/status/conversation":
                let body = #"{"active":false,"streamId":"conversation","status":"aborted","createdAt":1000,"generationProtocolVersion":2,"unrecoveredSteers":[{"steerId":"parked-1","clientSteerId":"client-1","text":"Keep these words"}]}"#
                return (Self.response(for: request, status: 200), Data(body.utf8))
            case "/api/messages/conversation":
                return (Self.response(for: request, status: 200), Data("[]".utf8))
            default:
                XCTFail("Unexpected request: \(request.url?.absoluteString ?? "nil")")
                return (Self.response(for: request, status: 404), Data())
            }
        }
        let (repository, handle) = try await makeRepository(dependencies: dependencies)

        _ = try await repository.reconcile(handle)
        _ = try await repository.reconcile(handle)

        let active = try await repository.recoverableGenerations()
        let terminal = try await repository.recoverableSteerBatches(
            conversationID: handle.conversationID
        )
        XCTAssertTrue(active.isEmpty, "Terminal steer leftovers must never enter active generation recovery")
        XCTAssertEqual(terminal.count, 1)
        XCTAssertEqual(terminal.first?.steers.map(\.id), ["parked-1"])

        RepositoryURLProtocolStub.handler = { request in
            switch request.url?.path {
            case "/api/agents/chat/status/conversation":
                let body = #"{"active":false,"streamId":"conversation","status":"aborted","createdAt":1000,"generationProtocolVersion":2}"#
                return (Self.response(for: request, status: 200), Data(body.utf8))
            case "/api/messages/conversation":
                return (Self.response(for: request, status: 200), Data("[]".utf8))
            default:
                XCTFail("Unexpected request: \(request.url?.absoluteString ?? "nil")")
                return (Self.response(for: request, status: 404), Data())
            }
        }
        _ = try await repository.reconcile(handle)
        let preservedWhenProjectionIsAbsent = try await repository.recoverableSteerBatches(
            conversationID: handle.conversationID
        )
        XCTAssertEqual(preservedWhenProjectionIsAbsent.first?.steers.map(\.id), ["parked-1"])

        RepositoryURLProtocolStub.handler = { request in
            switch request.url?.path {
            case "/api/agents/chat/status/conversation":
                let body = #"{"active":false,"streamId":"conversation","status":"aborted","createdAt":1000,"generationProtocolVersion":2,"unrecoveredSteers":[]}"#
                return (Self.response(for: request, status: 200), Data(body.utf8))
            case "/api/messages/conversation":
                return (Self.response(for: request, status: 200), Data("[]".utf8))
            default:
                XCTFail("Unexpected request: \(request.url?.absoluteString ?? "nil")")
                return (Self.response(for: request, status: 404), Data())
            }
        }

        _ = try await repository.reconcile(handle)
        let cleared = try await repository.recoverableSteerBatches(
            conversationID: handle.conversationID
        )
        XCTAssertTrue(cleared.isEmpty)
    }

    func testFinalAndAbortTerminalFramesPersistSteerLeftoversOutsideActiveRecovery() async throws {
        let finalTransport = FiniteGenerationStreamTransport(events: [ServerSentEvent(
            id: "final-1",
            data: #"{"final":true,"pendingSteers":[{"steerId":"final-leftover","clientSteerId":"final-client","text":"Use this next"}],"responseMessage":{"text":"Done"}}"#
        )])
        let (finalRepository, finalHandle) = try await makeRepository(
            eventStreamTransport: finalTransport
        )
        let finalStream = await finalRepository.snapshots(for: finalHandle)
        var finalSnapshot: GenerationSnapshot?
        for try await snapshot in finalStream { finalSnapshot = snapshot }

        XCTAssertEqual(finalSnapshot?.state, .completed)
        let finalActive = try await finalRepository.recoverableGenerations()
        let finalBatches = try await finalRepository.recoverableSteerBatches(
            conversationID: finalHandle.conversationID
        )
        XCTAssertTrue(finalActive.isEmpty)
        XCTAssertEqual(finalBatches.first?.steers.map(\.id), ["final-leftover"])

        RepositoryURLProtocolStub.handler = { request in
            XCTAssertEqual(request.url?.path, "/api/agents/chat/abort")
            let body = #"{"success":true,"aborted":"conversation","generationProtocolVersion":2,"pendingSteers":[{"steerId":"abort-leftover","clientSteerId":"abort-client","text":"Keep after abort"}]}"#
            return (Self.response(for: request, status: 200), Data(body.utf8))
        }
        let abortTransport = FiniteGenerationStreamTransport(events: [ServerSentEvent(
            id: "abort-final",
            data: #"{"final":true,"aborted":true,"pendingSteers":[{"steerId":"abort-leftover","clientSteerId":"abort-client","text":"Keep after abort"}],"responseMessage":{"text":"Partial","unfinished":true}}"#
        )])
        let (abortRepository, abortHandle) = try await makeRepository(
            eventStreamTransport: abortTransport
        )

        try await abortRepository.stop(abortHandle)
        let abortStream = await abortRepository.snapshots(for: abortHandle)
        var abortSnapshot: GenerationSnapshot?
        for try await snapshot in abortStream { abortSnapshot = snapshot }

        XCTAssertEqual(abortSnapshot?.state, .aborted)
        let abortActive = try await abortRepository.recoverableGenerations()
        let abortBatches = try await abortRepository.recoverableSteerBatches(
            conversationID: abortHandle.conversationID
        )
        XCTAssertTrue(abortActive.isEmpty)
        XCTAssertEqual(abortBatches.first?.steers.map(\.id), ["abort-leftover"])
    }

    func testAbortAcknowledgementPreservesPendingSteerInRecoveryCheckpoint() async throws {
        RepositoryURLProtocolStub.handler = { request in
            XCTAssertEqual(request.url?.path, "/api/agents/chat/abort")
            let body = #"{"success":true,"aborted":"conversation","generationProtocolVersion":2,"pendingSteers":[{"steerId":"abort-leftover","text":"Send this later","createdAt":1720000000100}]}"#
            return (Self.response(for: request, status: 200), Data(body.utf8))
        }
        let (repository, handle) = try await makeRepository()

        try await repository.stop(handle)
        let recoverable = try await repository.recoverableGenerations()

        XCTAssertEqual(recoverable.count, 1)
        XCTAssertEqual(recoverable.first?.state, .stopping)
        XCTAssertEqual(recoverable.first?.recoverableSteers.map(\.id), ["abort-leftover"])
    }

    func testJoblessReconciliationDoesNotClaimANewerAssistantResponse() async throws {
        RepositoryURLProtocolStub.handler = { request in
            switch request.url?.path {
            case "/api/agents/chat/status/conversation":
                let body = #"{"active":false,"streamId":"conversation","status":"settled","generationProtocolVersion":2}"#
                return (Self.response(for: request, status: 200), Data(body.utf8))
            case "/api/messages/conversation":
                let body = #"[{"messageId":"assistant-a","conversationId":"conversation","sender":"Assistant","isCreatedByUser":false,"text":"Original response"},{"messageId":"assistant-b","conversationId":"conversation","sender":"Assistant","isCreatedByUser":false,"text":"Newer replacement"}]"#
                return (Self.response(for: request, status: 200), Data(body.utf8))
            default:
                XCTFail("Unexpected request: \(request.url?.absoluteString ?? "nil")")
                return (Self.response(for: request, status: 404), Data())
            }
        }
        let (repository, handle) = try await makeRepository()

        let snapshot = try await repository.reconcile(handle)

        XCTAssertEqual(snapshot.state, .completed)
        XCTAssertNil(
            snapshot.response,
            "A jobless status without responseMessageId must refresh history without attaching another generation's answer"
        )
    }

    func testStreamReplacementReconcilesImmediatelyAsSuperseded() async throws {
        RepositoryURLProtocolStub.handler = { request in
            XCTAssertEqual(request.url?.path, "/api/agents/chat/status/conversation")
            let body = #"{"active":true,"streamId":"conversation","status":"running","createdAt":2000,"generationProtocolVersion":2}"#
            return (Self.response(for: request, status: 200), Data(body.utf8))
        }
        let streamTransport = FailingGenerationStreamTransport(
            error: .httpStatus(409, message: nil, retryAfter: nil)
        )
        let (repository, handle) = try await makeRepository(eventStreamTransport: streamTransport)

        let stream = await repository.snapshots(for: handle)
        var snapshots: [GenerationSnapshot] = []
        for try await snapshot in stream { snapshots.append(snapshot) }

        XCTAssertEqual(snapshots.map(\.state), [.superseded])
    }
}
