import LibreChatDomain
import LibreChatProtocol
import XCTest
@testable import LibreChat

actor ProjectPaginationRaceRepositoryDouble: ProjectRepository {
    func projects(options: ChatProjectListOptions) async throws -> ChatProjectPage {
        if options.cursor == "next" {
            try await Task.sleep(for: .milliseconds(150))
            throw LibreChatProtocolError.unauthorized
        }
        let fresh = options.search == "fresh"
        return ChatProjectPage(
            projects: [ChatProject(
                id: ProjectID(rawValue: fresh ? "fresh" : "initial"),
                name: fresh ? "Fresh result" : "Initial result",
                conversationCount: 0
            )],
            nextCursor: fresh ? nil : "next"
        )
    }

    func project(id: ProjectID) -> ChatProject {
        ChatProject(id: id, name: "Project", conversationCount: 0)
    }

    func createProject(_ input: CreateChatProjectInput) -> ChatProject {
        ChatProject(id: .init(rawValue: "created"), name: input.name, conversationCount: 0)
    }

    func updateProject(id: ProjectID, input: UpdateChatProjectInput) -> ChatProject {
        ChatProject(id: id, name: input.name ?? "Project", conversationCount: 0)
    }

    func deleteProject(id: ProjectID) -> DeleteChatProjectResult {
        DeleteChatProjectResult(deletedCount: 1, modifiedCount: 0)
    }

    func assignConversation(
        id: ConversationID,
        to projectID: ProjectID?
    ) -> ConversationProjectAssignment {
        ConversationProjectAssignment(
            conversation: Conversation(id: id, title: "Conversation", projectID: projectID),
            previousProjectID: nil,
            projectID: projectID
        )
    }

    func projectConversations(
        projectID: ProjectID,
        cursor: String?,
        limit: Int
    ) -> ConversationPage {
        ConversationPage(conversations: [])
    }
}
