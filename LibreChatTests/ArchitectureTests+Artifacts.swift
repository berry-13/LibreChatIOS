import LibreChatDomain
import LibreChatProtocol
import XCTest
@testable import LibreChat

extension ArchitectureTests {
    func testArtifactEditingRemainsReadOnlyWhileGenerationAwaitsApproval() async throws {
        let handle = GenerationHandle(
            profileID: ServerProfileID(rawValue: "profile"),
            accountID: AccountID(rawValue: "account"),
            clientRequestID: UUID(),
            streamID: "conversation",
            conversationID: ConversationID(rawValue: "conversation"),
            generationCreatedAt: 2_000,
            protocolVersion: 2
        )
        let interaction = PendingInteraction.userQuestion(
            UserQuestion(id: "question", prompt: "Which version should I use?")
        )
        let pending = GenerationSnapshot(
            handle: handle,
            state: .awaitingApproval(interaction),
            pendingInteraction: interaction
        )
        let rawArtifact = """
        :::artifact{identifier="notes" type="text/plain" title="Notes"}
        Current content
        :::
        """
        let artifact = try XCTUnwrap(
            ArtifactParser.parse(
                messageID: MessageID(rawValue: "assistant"),
                text: rawArtifact
            ).artifacts.first
        )
        let root = ChatMessage(
            id: MessageID(rawValue: "root"),
            conversationID: handle.conversationID,
            content: [.text("Build an artifact")],
            author: .user
        )
        let assistant = ChatMessage(
            id: artifact.identity.messageID,
            conversationID: handle.conversationID,
            parentMessageID: root.id,
            content: [.text(rawArtifact)],
            author: .assistant(name: "Assistant"),
            isUnfinished: false,
            artifactCatalog: [artifact]
        )
        let repository = ChatFeatureRepositoryDouble(
            recoverableSnapshots: [pending],
            reconciliations: [handle: pending],
            resumeFailure: .transport("stream unavailable"),
            resumeFailureCall: 1,
            serverMessages: [root, assistant]
        )
        let model = makeInteractionChatModel(handle: handle, repository: repository)
        await model.loadIfNeeded()
        for _ in 0..<100 {
            if !model.isStreaming { break }
            await Task.yield()
        }

        XCTAssertEqual(model.generationSnapshot?.pendingInteraction, interaction)
        XCTAssertFalse(model.isStreaming)
        XCTAssertFalse(model.canEditArtifacts(in: assistant.id))
        do {
            try await model.editArtifact(artifact, updatedContent: "Unsafe update\n")
            XCTFail("A paused generation must retain exclusive artifact mutation ownership")
        } catch let error as ArtifactEditError {
            XCTAssertEqual(error, .unavailable)
        }
        let updateCount = await repository.artifactUpdateCount()
        XCTAssertEqual(updateCount, 0)
    }
}
