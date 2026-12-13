import LibreChatDomain
import LibreChatProtocol
import XCTest
@testable import LibreChat

actor ProjectRepositoryDouble: ProjectRepository {
    private var lastUpdate: UpdateChatProjectInput?

    func capturedUpdate() -> UpdateChatProjectInput? { lastUpdate }

    func projects(options: ChatProjectListOptions) -> ChatProjectPage {
        ChatProjectPage(projects: [])
    }

    func project(id: ProjectID) -> ChatProject {
        ChatProject(id: id, name: "Project", conversationCount: 0)
    }

    func createProject(_ input: CreateChatProjectInput) -> ChatProject {
        ChatProject(
            id: ProjectID(rawValue: "project"),
            name: input.name,
            description: input.description,
            conversationCount: 0
        )
    }

    func updateProject(id: ProjectID, input: UpdateChatProjectInput) -> ChatProject {
        lastUpdate = input
        return ChatProject(
            id: id,
            name: input.name ?? "Project",
            description: input.description,
            conversationCount: 0
        )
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
