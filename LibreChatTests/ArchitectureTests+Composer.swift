import LibreChatDomain
import LibreChatProtocol
import XCTest
@testable import LibreChat

extension ArchitectureTests {
    func testCompatibilityDisabledChatKeepsItsDraftEditableButCannotSend() async {
        let conversation = Conversation(
            id: ConversationID(localDraftID: UUID()),
            title: "Offline draft",
            model: "fixture-model",
            target: ConversationTarget(endpoint: "openAI", model: "fixture-model")
        )
        let model = ChatModel(
            conversation: conversation,
            profileID: ServerProfileID(rawValue: "profile"),
            accountID: AccountID(rawValue: "account"),
            repository: ChatFeatureRepositoryDouble(
                sendError: LibreChatProtocolError.unsupported("Not used by this test.")
            ),
            uploadManager: nil,
            canGenerate: { false },
            compatibilityWarning: { "This server cannot start generation." },
            onUnauthorized: {},
            onConversationIdentityChanged: { _, _ in }
        )
        await model.loadIfNeeded()
        model.draft = "Keep working offline"

        XCTAssertTrue(model.canEditDraft)
        XCTAssertFalse(model.canSend)
        XCTAssertEqual(model.generationDisabledReason, "This server cannot start generation.")
    }

    func testComposerExecutionScopeRedactsServerOwnedIdentifiers() async {
        let conversation = Conversation(
            id: ConversationID(localDraftID: UUID()),
            title: "Scoped model spec",
            model: "fixture-model",
            target: ConversationTarget(
                endpoint: "agents",
                model: "fixture-model",
                spec: "Research mode",
                ephemeralAgent: EphemeralAgentConfiguration(
                    mcpServers: ["private-connector", "finance-internal"],
                    webSearch: true,
                    fileSearch: true,
                    executeCode: true,
                    memory: true,
                    artifacts: .named("private-artifact-prompt")
                )
            )
        )
        let model = ChatModel(
            conversation: conversation,
            profileID: ServerProfileID(rawValue: "profile"),
            accountID: AccountID(rawValue: "account"),
            repository: ChatFeatureRepositoryDouble(
                sendError: LibreChatProtocolError.unsupported("Not used by this test.")
            ),
            uploadManager: nil,
            canGenerate: { true },
            compatibilityWarning: { nil },
            onUnauthorized: {},
            onConversationIdentityChanged: { _, _ in }
        )
        await model.loadIfNeeded()

        XCTAssertEqual(
            model.executionCapabilities,
            [
                "Web search",
                "File search",
                "Code execution",
                "Memory",
                "MCP (2 servers)",
                "Artifacts"
            ]
        )
        XCTAssertFalse(model.executionCapabilities?.joined().contains("private-connector") ?? true)
        XCTAssertFalse(model.executionCapabilities?.joined().contains("private-artifact-prompt") ?? true)

        let unsafeModel = ChatModel(
            conversation: Conversation(
                id: ConversationID(localDraftID: UUID()),
                title: "Unsafe model spec",
                model: "fixture-model",
                target: ConversationTarget(
                    endpoint: "agents",
                    model: "fixture-model",
                    spec: "Unsafe mode",
                    ephemeralAgent: EphemeralAgentConfiguration(
                        mcpServers: ["unsafe\u{0000}connector"],
                        webSearch: true
                    )
                )
            ),
            profileID: ServerProfileID(rawValue: "profile"),
            accountID: AccountID(rawValue: "account"),
            repository: ChatFeatureRepositoryDouble(
                sendError: LibreChatProtocolError.unsupported("Not used by this test.")
            ),
            uploadManager: nil,
            canGenerate: { true },
            compatibilityWarning: { nil },
            onUnauthorized: {},
            onConversationIdentityChanged: { _, _ in }
        )
        await unsafeModel.loadIfNeeded()
        XCTAssertNil(unsafeModel.executionCapabilities)
    }

    func testStreamingChatKeepsComposerEditableAndPersistsNextMessageWithoutSecondPost() async throws {
        let profileID = ServerProfileID(rawValue: "profile")
        let accountID = AccountID(rawValue: "account")
        let conversationID = ConversationID(rawValue: "conversation")
        let conversation = Conversation(
            id: conversationID,
            title: "Queue test",
            model: "fixture-model",
            target: ConversationTarget(
                endpoint: "agents",
                model: "fixture-model",
                agentID: "agent"
            )
        )
        let handle = GenerationHandle(
            profileID: profileID,
            accountID: accountID,
            clientRequestID: UUID(),
            streamID: conversationID.rawValue,
            conversationID: conversationID,
            generationCreatedAt: 1_000,
            protocolVersion: 2
        )
        let streaming = GenerationSnapshot(
            handle: handle,
            state: .streaming,
            response: ChatMessage(
                id: MessageID(rawValue: "assistant-streaming"),
                conversationID: conversationID,
                parentMessageID: MessageID(rawValue: "server-user-1"),
                content: [.text("Working")],
                author: .assistant(name: "Assistant"),
                isUnfinished: true
            )
        )
        let repository = ChatFeatureRepositoryDouble(
            sendOutcome: .streaming(handle),
            streamSnapshots: [handle: [streaming]],
            keepsStreamsOpen: true
        )
        let namespace = try FollowUpQueueNamespace(
            profileID: profileID,
            accountID: accountID,
            conversationID: conversationID
        )
        await repository.seedFollowUpQueue(try FollowUpQueueSnapshot(namespace: namespace))
        let model = ChatModel(
            conversation: conversation,
            profileID: profileID,
            accountID: accountID,
            repository: repository,
            uploadManager: nil,
            canGenerate: { true },
            compatibilityWarning: { nil },
            onUnauthorized: {},
            onConversationIdentityChanged: { _, _ in }
        )
        await model.loadIfNeeded()
        model.draft = "First prompt"
        model.draftChanged()
        model.send()
        for _ in 0..<1_000 {
            if model.generationSnapshot?.handle == handle { break }
            await Task.yield()
        }

        XCTAssertTrue(model.isStreaming)
        XCTAssertTrue(model.canEditDraft)
        model.draft = "Follow up after this response"
        model.draftChanged()
        XCTAssertTrue(model.canQueueFollowUp)
        model.queueDraftFollowUp()
        for _ in 0..<1_000 {
            if model.activeFollowUpItems.count == 1 { break }
            await Task.yield()
        }

        XCTAssertEqual(model.activeFollowUpItems.map(\.text), ["Follow up after this response"])
        XCTAssertEqual(model.draft, "")
        let sendCount = await repository.sendCount()
        XCTAssertEqual(sendCount, 1, "Queueing must persist locally without posting another generation")

        await repository.finishStreams()
    }

    func testTextTypedWhileAMessageIsQueuedStays() async throws {
        let profileID = ServerProfileID(rawValue: "profile")
        let accountID = AccountID(rawValue: "account")
        let conversationID = ConversationID(rawValue: "conversation")
        let conversation = Conversation(
            id: conversationID,
            title: "Queue test",
            model: "fixture-model",
            target: ConversationTarget(
                endpoint: "agents",
                model: "fixture-model",
                agentID: "agent"
            )
        )
        let handle = GenerationHandle(
            profileID: profileID,
            accountID: accountID,
            clientRequestID: UUID(),
            streamID: conversationID.rawValue,
            conversationID: conversationID,
            generationCreatedAt: 1_000,
            protocolVersion: 2
        )
        let streaming = GenerationSnapshot(
            handle: handle,
            state: .streaming,
            response: ChatMessage(
                id: MessageID(rawValue: "assistant-streaming"),
                conversationID: conversationID,
                parentMessageID: MessageID(rawValue: "server-user-1"),
                content: [.text("Working")],
                author: .assistant(name: "Assistant"),
                isUnfinished: true
            )
        )
        let repository = ChatFeatureRepositoryDouble(
            sendOutcome: .streaming(handle),
            streamSnapshots: [handle: [streaming]],
            keepsStreamsOpen: true
        )
        let namespace = try FollowUpQueueNamespace(
            profileID: profileID,
            accountID: accountID,
            conversationID: conversationID
        )
        await repository.seedFollowUpQueue(try FollowUpQueueSnapshot(namespace: namespace))
        let model = ChatModel(
            conversation: conversation,
            profileID: profileID,
            accountID: accountID,
            repository: repository,
            uploadManager: nil,
            canGenerate: { true },
            compatibilityWarning: { nil },
            onUnauthorized: {},
            onConversationIdentityChanged: { _, _ in }
        )
        await model.loadIfNeeded()
        model.draft = "First prompt"
        model.draftChanged()
        model.send()
        for _ in 0..<1_000 {
            if model.generationSnapshot?.handle == handle { break }
            await Task.yield()
        }

        XCTAssertTrue(model.isStreaming)
        XCTAssertTrue(model.canEditDraft)
        model.draft = "Follow up after this response"
        model.draftChanged()
        XCTAssertTrue(model.canQueueFollowUp)
        model.serverQueueUnsupported = true
        await repository.holdFollowUpQueue(true)
        model.queueDraftFollowUp()
        model.draft = "Typed while it was being queued"
        model.draftChanged()
        await repository.holdFollowUpQueue(false)
        for _ in 0..<1_000 {
            if model.activeFollowUpItems.count == 1 { break }
            await Task.yield()
        }

        for _ in 0..<1_000 where model.followUpOperation != nil { await Task.yield() }
        XCTAssertEqual(model.activeFollowUpItems.map(\.text), ["Follow up after this response"])
        XCTAssertEqual(model.draft, "Typed while it was being queued")

        await repository.finishStreams()
    }

    /// The reply ends just before or just after the tap on the up arrow.
    func testOneTapSendsOnceWhenTheReplyEndsAtTheSameMoment() async throws {
        enum Tap: CaseIterable { case whileItIsSaved, afterStop, afterItEnded, beforeItEnded, beforeItEndedAndStored }
        let failure = GenerationFailure(code: "timeout", message: "No answer", isRecoverable: false)
        for end in [GenerationState.completed, .aborted, .failed(failure)] {
            for tap in Tap.allCases {
                if tap == .afterStop, end != .aborted { continue }
                // After a finished reply the queue itself sends what it holds.
                if tap == .beforeItEndedAndStored, end == .completed { continue }
                let label = "\(end), \(tap)"
                let profileID = ServerProfileID(rawValue: "profile")
                let accountID = AccountID(rawValue: "account")
                let conversationID = ConversationID(rawValue: "conversation")
                let handle = GenerationHandle(
                    profileID: profileID, accountID: accountID, clientRequestID: UUID(),
                    streamID: conversationID.rawValue, conversationID: conversationID,
                    generationCreatedAt: 1_000, protocolVersion: 2
                )
                let question = ChatMessage(
                    id: MessageID(rawValue: "server-user-1"), conversationID: conversationID,
                    content: [.text("First")], author: .user
                )
                let answer = ChatMessage(
                    id: MessageID(rawValue: "server-answer-1"), conversationID: conversationID,
                    parentMessageID: question.id, content: [.text("Working")], author: .assistant(name: "Assistant")
                )
                let repository = ChatFeatureRepositoryDouble(
                    sendOutcome: .streaming(handle),
                    serverMessages: [question, answer],
                    streamSnapshots: [handle: [GenerationSnapshot(handle: handle, state: .streaming, response: answer)]],
                    keepsStreamsOpen: true
                )
                await repository.seedFollowUpQueue(try FollowUpQueueSnapshot(namespace: FollowUpQueueNamespace(
                    profileID: profileID, accountID: accountID, conversationID: conversationID
                )))
                let model = ChatModel(
                    conversation: Conversation(
                        id: conversationID, title: "Test",
                        target: ConversationTarget(endpoint: "agents", agentID: "agent")
                    ),
                    profileID: profileID, accountID: accountID, repository: repository, uploadManager: nil,
                    canGenerate: { true }, compatibilityWarning: { nil }, onUnauthorized: {},
                    onConversationIdentityChanged: { _, _ in }
                )
                func wait(_ what: String, until condition: () async -> Bool) async {
                    for _ in 0..<400 {
                        if await condition() { return }
                        try? await Task.sleep(for: .milliseconds(5))
                    }
                    XCTFail("\(label): \(what)")
                }
                let terminal = GenerationSnapshot(handle: handle, state: end, response: answer)
                await model.loadIfNeeded()
                model.draft = "First"
                model.submitDraft()
                await wait("the reply runs") { model.activeFollowUpSource != nil }
                model.draft = "Second"

                switch tap {
                case .whileItIsSaved:
                    await repository.holdMessages(true)
                    await repository.endStream(of: handle, with: terminal)
                    await wait("the reply is being saved") { model.generationSnapshot?.state == end }
                    XCTAssertTrue(model.isStreaming && model.canSubmitDuringReply, label)
                    model.submitDraft()
                    await repository.holdMessages(false)
                case .afterStop:
                    model.stop()
                    XCTAssertTrue(model.canSubmitDuringReply, label)
                    model.submitDraft()
                    await repository.endStream(of: handle, with: terminal)
                case .afterItEnded:
                    await repository.endStream(of: handle, with: terminal)
                    await wait("the chat is free") { model.canSend }
                    model.submitDraft()
                case .beforeItEnded:
                    await repository.holdFollowUpQueue(true)
                    model.submitDraft()
                    await repository.endStream(of: handle, with: terminal)
                    await wait("the reply has ended") { model.generationSnapshot?.state == end }
                    await repository.holdFollowUpQueue(false)
                case .beforeItEndedAndStored:
                    await repository.holdStoredFollowUp(true)
                    model.submitDraft()
                    await wait("the message is stored") {
                        await (try? repository.followUpQueue(conversationID: conversationID))?.items.count == 1
                    }
                    await repository.endStream(of: handle, with: terminal)
                    await wait("the reply has ended") { model.generationSnapshot?.state == end }
                    await repository.holdStoredFollowUp(false)
                }

                await wait("the message is sent") { await repository.sendCount() == 2 }
                await wait("the second reply runs") { model.activeFollowUpSource != nil }
                try await Task.sleep(for: .milliseconds(50))
                let sends = await repository.sendCount()
                XCTAssertEqual(sends, 2, "\(label): sent once")
                XCTAssertEqual(model.draft, "", label)
                XCTAssertTrue(model.activeFollowUpItems.isEmpty, label)
                await repository.finishStreams()
            }
        }
    }
}
