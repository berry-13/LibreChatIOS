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
}
