import Foundation

public struct ProjectPermissions: Codable, Equatable, Sendable {
    public let use: Bool
    public let create: Bool

    public init(use: Bool, create: Bool) {
        self.use = use
        self.create = use && create
    }
}

/// The app uses project metadata and preserves server-managed instructions and files.
public struct ChatProject: Codable, Equatable, Hashable, Identifiable, Sendable {
    public let id: ProjectID
    public var name: String
    public var description: String?
    public var conversationCount: Int
    public var lastConversationAt: Date?
    public var lastConversationID: ConversationID?
    public var createdAt: Date?
    public var updatedAt: Date?
    /// Workspace instructions added to new turns in the project's chats.
    public var instructions: String?
    /// Revision an instructions edit is based on; the server rejects a stale one.
    public var contextRevision: Int?
    public var fileIDs: [String]?

    public init(
        id: ProjectID,
        name: String,
        description: String? = nil,
        conversationCount: Int,
        lastConversationAt: Date? = nil,
        lastConversationID: ConversationID? = nil,
        createdAt: Date? = nil,
        updatedAt: Date? = nil,
        instructions: String? = nil,
        contextRevision: Int? = nil,
        fileIDs: [String]? = nil
    ) {
        self.instructions = instructions
        self.contextRevision = contextRevision
        self.fileIDs = fileIDs
        self.id = id
        self.name = name
        self.description = description
        self.conversationCount = conversationCount
        self.lastConversationAt = lastConversationAt
        self.lastConversationID = lastConversationID
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }
}

public enum ChatProjectSortBy: String, Codable, CaseIterable, Sendable {
    case name
    case createdAt
    case lastConversationAt
}

public enum ChatProjectSortDirection: String, Codable, CaseIterable, Sendable {
    case ascending = "asc"
    case descending = "desc"
}

/// Pagination and ordering options accepted by `GET /api/projects`.
/// Nil leaves server defaults in effect.
public struct ChatProjectListOptions: Codable, Equatable, Sendable {
    public var cursor: String?
    public var limit: Int?
    public var sortBy: ChatProjectSortBy?
    public var sortDirection: ChatProjectSortDirection?
    public var search: String?

    public init(
        cursor: String? = nil,
        limit: Int? = nil,
        sortBy: ChatProjectSortBy? = nil,
        sortDirection: ChatProjectSortDirection? = nil,
        search: String? = nil
    ) {
        self.cursor = cursor
        self.limit = limit
        self.sortBy = sortBy
        self.sortDirection = sortDirection
        self.search = search
    }
}

public struct ChatProjectPage: Codable, Equatable, Sendable {
    public var projects: [ChatProject]
    public var nextCursor: String?

    public init(projects: [ChatProject], nextCursor: String? = nil) {
        self.projects = projects
        self.nextCursor = nextCursor
    }
}

public struct CreateChatProjectInput: Codable, Equatable, Sendable {
    public var name: String
    public var description: String?

    public init(name: String, description: String? = nil) {
        self.name = name
        self.description = description
    }
}

/// A partial project update. A nil field is omitted from the PATCH body.
public struct UpdateChatProjectInput: Codable, Equatable, Sendable {
    public var name: String?
    public var description: String?
    public var instructions: String?
    public var contextRevision: Int?

    public init(
        name: String? = nil,
        description: String? = nil,
        instructions: String? = nil,
        contextRevision: Int? = nil
    ) {
        self.name = name
        self.description = description
        self.instructions = instructions
        self.contextRevision = contextRevision
    }
}

/// One reference file of a project. A file that was deleted, expired, or is
/// no longer the caller's stays listed as unavailable, without its metadata.
public struct ChatProjectFile: Codable, Equatable, Identifiable, Sendable {
    public var fileID: String
    public var filename: String?
    public var mimeType: String?
    public var bytes: Int?
    public var isAvailable: Bool

    public var id: String { fileID }

    public init(fileID: String, filename: String? = nil, mimeType: String? = nil, bytes: Int? = nil, isAvailable: Bool) {
        self.fileID = fileID
        self.filename = filename
        self.mimeType = mimeType
        self.bytes = bytes
        self.isAvailable = isAvailable
    }
}

/// A page of the caller's files that are not yet in the project.
public struct ChatProjectAvailableFilePage: Equatable, Sendable {
    public var files: [ChatProjectFile]
    public var nextCursor: String?

    public init(files: [ChatProjectFile], nextCursor: String?) {
        self.files = files
        self.nextCursor = nextCursor
    }
}

/// Authoritative response after moving a conversation into, between, or out
/// of a project. Both project IDs are nullable because unassignment is a
/// supported server operation.
public struct ConversationProjectAssignment: Codable, Equatable, Sendable {
    public var conversation: Conversation
    public var previousProjectID: ProjectID?
    public var projectID: ProjectID?

    public init(
        conversation: Conversation,
        previousProjectID: ProjectID?,
        projectID: ProjectID?
    ) {
        self.conversation = conversation
        self.previousProjectID = previousProjectID
        self.projectID = projectID
    }
}

public struct DeleteChatProjectResult: Codable, Equatable, Sendable {
    public var deletedCount: Int
    public var modifiedCount: Int

    public init(deletedCount: Int, modifiedCount: Int) {
        self.deletedCount = deletedCount
        self.modifiedCount = modifiedCount
    }
}

// Short names make the domain pleasant to use without obscuring the server's
// `ChatProject` terminology in the canonical types above.
public typealias ProjectListOptions = ChatProjectListOptions
public typealias ProjectListSortBy = ChatProjectSortBy
public typealias ProjectListSortDirection = ChatProjectSortDirection
public typealias ProjectPage = ChatProjectPage
public typealias ProjectAssignmentResult = ConversationProjectAssignment
