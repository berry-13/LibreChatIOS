import Foundation
import LibreChatDomain
import LibreChatProtocol
import OSLog

extension LibreChatRepository {
    func projects(options: ChatProjectListOptions = .init()) async throws -> ChatProjectPage {
        try await runtime.restClient.send(LibreChatProjectsAPI.list(options)).domainModel()
    }

    func project(id: ProjectID) async throws -> ChatProject {
        let project = try await runtime.restClient.send(try LibreChatProjectsAPI.project(id: id)).domainModel()
        // Detail-screen rename/delete act on model.project.id; a stale or
        // foreign payload must never become the authoritative project.
        guard project.id == id else {
            throw LibreChatProtocolError.invalidResponse
        }
        return project
    }

    func createProject(_ input: CreateChatProjectInput) async throws -> ChatProject {
        let request = try LibreChatProjectsAPI.create(input)
        return try await runtime.restClient.send(request).domainModel()
    }

    func updateProject(
        id: ProjectID,
        input: UpdateChatProjectInput
    ) async throws -> ChatProject {
        let request = try LibreChatProjectsAPI.update(id: id, input: input)
        let project = try await runtime.restClient.send(request).domainModel()
        // A stale or foreign 2xx payload must never replace the edited
        // project in local state: the id must match and every submitted
        // field must be echoed.
        guard project.id == id else {
            throw LibreChatProtocolError.invalidResponse
        }
        if let name = input.name, project.name != name {
            throw LibreChatProtocolError.invalidResponse
        }
        if let description = input.description,
           normalizedOptional(project.description) != normalizedOptional(description) {
            throw LibreChatProtocolError.invalidResponse
        }
        return project
    }

    private func normalizedOptional(_ value: String?) -> String {
        (value ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func deleteProject(id: ProjectID) async throws -> DeleteChatProjectResult {
        let accountID = try activeAccountID()
        let result = try await runtime.restClient.send(try LibreChatProjectsAPI.delete(id: id)).domainModel()
        do {
            try await cache.clearProjectMembership(
                projectID: id,
                profileID: profile.id,
                accountID: accountID
            )
        } catch {
            AppLog.persistence.error("Could not reconcile cached project membership after deletion.")
        }
        return result
    }

    func assignConversation(
        id: ConversationID,
        to projectID: ProjectID?
    ) async throws -> ConversationProjectAssignment {
        let accountID = try activeAccountID()
        let request = try LibreChatProjectsAPI.assign(conversationID: id, projectID: projectID)
        let assignment = try await runtime.restClient.send(request).domainModel()
        // A stale or malformed success payload naming a different
        // conversation or project must never be persisted or surfaced as a
        // completed move.
        guard assignment.conversation.id == id,
              assignment.projectID == projectID else {
            throw LibreChatProtocolError.invalidResponse
        }
        try await cache.save(
            page: ConversationPage(conversations: [assignment.conversation]),
            profileID: profile.id,
            accountID: accountID,
            completeSynchronization: false
        )
        return assignment
    }

    func projectConversations(
        projectID: ProjectID,
        cursor: String? = nil,
        limit: Int = 25
    ) async throws -> ConversationPage {
        var queryItems = [
            URLQueryItem(name: "projectId", value: projectID.rawValue),
            URLQueryItem(name: "limit", value: String(limit)),
            URLQueryItem(name: "isArchived", value: "false"),
            URLQueryItem(name: "sortBy", value: "updatedAt"),
            URLQueryItem(name: "sortDirection", value: "desc")
        ]
        if let cursor { queryItems.append(URLQueryItem(name: "cursor", value: cursor)) }
        let request = APIRequest<LibreChatConversationPageDTO>(
            path: "api/convos",
            queryItems: queryItems,
            retryPolicy: .idempotent(maximumAttempts: 2)
        )
        return try await runtime.restClient.send(request).domainModel()
    }
}

extension LibreChatRepository {
    var projectLimits: ChatProjectLimits {
        ChatProjectLimits(startupConfiguration?.projects)
    }

    /// The web's `canUploadFromDevice`: the agents endpoint offers file
    /// search and the role may use it.
    func canUploadProjectFiles() async -> Bool {
        guard (try? activeAccountID()) != nil,
              let roleName = activeUserRole?.trimmingCharacters(in: .whitespacesAndNewlines),
              !roleName.isEmpty,
              let roleRequest = try? LibreChatRolesAPI.get(roleName: roleName) else { return false }
        async let endpoints = try? runtime.restClient.send(APIRequest<JSONValue>(
            path: "api/endpoints",
            retryPolicy: .idempotent(maximumAttempts: 2)
        ))
        async let role = try? runtime.restClient.send(roleRequest)
        let (endpointsValue, roleValue) = await (endpoints, role)
        return roleValue?.permissions?.fileSearch?.use == true
            && endpointsValue?.objectValue?["agents"]?.objectValue?["capabilities"]?.arrayValue?
                .contains(where: { $0.stringValue == "file_search" }) == true
    }

    /// Uploads a device file for project search and returns its file id once
    /// the server has embedded it.
    func uploadProjectSearchFile(
        at fileURL: URL,
        filename: String,
        mimeType: String,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws -> String {
        _ = try activeAccountID()
        let fileID = UUID().uuidString.lowercased()
        let boundary = "LibreChat-\(UUID().uuidString)"
        let bodyURL = FileManager.default.temporaryDirectory.appending(path: "project-upload-\(fileID).body")
        defer { try? FileManager.default.removeItem(at: bodyURL) }
        try LibreChatProjectUpload.writeBody(
            from: fileURL,
            filename: filename,
            mimeType: mimeType,
            fileID: fileID,
            boundary: boundary,
            to: bodyURL
        )
        let uploaded = try await runtime.restClient.sendUploadFile(
            LibreChatProjectUpload.request(boundary: boundary),
            bodyFileURL: bodyURL,
            progress: progress
        )
        guard let uploadedID = uploaded.fileID, LibreChatProjectUpload.isSearchable(uploaded) else {
            throw LibreChatProtocolError.unsupported("The uploaded file could not be prepared for project search.")
        }
        return uploadedID
    }

    func projectFiles(id: ProjectID) async throws -> [ChatProjectFile] {
        _ = try activeAccountID()
        let files = try await runtime.restClient.send(LibreChatProjectResourcesAPI.files(id: id))
        return files.compactMap { $0.domainModel(defaultAvailable: false) }
    }

    func availableProjectFiles(
        id: ProjectID,
        search: String?,
        cursor: String?
    ) async throws -> ChatProjectAvailableFilePage {
        _ = try activeAccountID()
        let page = try await runtime.restClient.send(
            LibreChatProjectResourcesAPI.availableFiles(id: id, search: search, cursor: cursor)
        )
        return ChatProjectAvailableFilePage(
            files: page.files.compactMap { $0.domainModel(defaultAvailable: true) },
            nextCursor: page.nextCursor?.isEmpty == false ? page.nextCursor : nil
        )
    }

    func addProjectFile(id: ProjectID, fileID: String) async throws -> ChatProject {
        _ = try activeAccountID()
        let project = try await runtime.restClient.send(
            LibreChatProjectResourcesAPI.addFile(id: id, fileID: fileID)
        ).domainModel()
        guard project.id == id else { throw LibreChatProtocolError.invalidResponse }
        return project
    }

    func removeProjectFile(id: ProjectID, fileID: String) async throws -> ChatProject {
        _ = try activeAccountID()
        let project = try await runtime.restClient.send(
            LibreChatProjectResourcesAPI.removeFile(id: id, fileID: fileID)
        ).domainModel()
        guard project.id == id else { throw LibreChatProtocolError.invalidResponse }
        return project
    }
}
