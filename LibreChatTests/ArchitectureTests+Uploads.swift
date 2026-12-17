import LibreChatDomain
import LibreChatProtocol
import XCTest
@testable import LibreChat

extension ArchitectureTests {
    func testMultipartUploadCarriesLibreChatMessageAttachmentMetadata() throws {
        let upload = PendingUpload(
            id: UUID(uuidString: "00000000-0000-0000-0000-000000000123")!,
            profileID: ServerProfileID(rawValue: "profile"),
            accountID: AccountID(rawValue: "account"),
            conversationID: ConversationID(localDraftID: UUID()),
            localURL: URL(fileURLWithPath: "/tmp/brief.pdf"),
            filename: "brief.pdf",
            mimeType: "application/pdf",
            endpoint: "agents",
            endpointType: "custom",
            width: 640,
            height: 480
        )

        let body = UploadManager.multipartBody(
            fileData: Data("contents".utf8),
            upload: upload,
            boundary: "Boundary"
        )
        let wire = try XCTUnwrap(String(data: body, encoding: .utf8))

        XCTAssertTrue(wire.contains("name=\"endpoint\"\r\n\r\nagents"))
        XCTAssertTrue(wire.contains("name=\"endpointType\"\r\n\r\ncustom"))
        XCTAssertTrue(wire.contains("name=\"file_id\"\r\n\r\n00000000-0000-0000-0000-000000000123"))
        XCTAssertTrue(wire.contains("name=\"message_file\"\r\n\r\ntrue"))
        XCTAssertTrue(wire.contains("name=\"width\"\r\n\r\n640"))
        XCTAssertTrue(wire.contains("name=\"height\"\r\n\r\n480"))
        XCTAssertFalse(wire.contains("name=\"conversationId\""), "The server placeholder is implicit for a local draft")
        XCTAssertTrue(wire.contains("name=\"file\"; filename=\"brief.pdf\""))
        XCTAssertTrue(wire.contains("Content-Type: application/pdf"))
    }

    func testQueuedUploadUsageBatchesAreStableDeduplicatedAndServerBounded() {
        let ids = (0..<23).map { "file-\($0)" } + ["file-3", "", "file-22"]

        let batches = UploadManager.fileUsageBatches(ids)

        XCTAssertEqual(batches.map(\.count), [10, 10, 3])
        XCTAssertEqual(batches.flatMap { $0 }, (0..<23).map { "file-\($0)" })
    }

    func testQueuedUploadOwnershipPersistsAndTransfersWithoutLosingRemoteFile() async throws {
        RepositoryURLProtocolStub.handler = { request in
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertEqual(request.url?.path, "/api/files/usage")
            return (Self.response(for: request, status: 200), Data(#"{"held":1}"#.utf8))
        }

        let dependencies = try AppDependencies(inMemory: true)
        let profileID = ServerProfileID(rawValue: "upload-profile")
        let accountID = AccountID(rawValue: "upload-account")
        let conversationID = ConversationID(rawValue: "upload-conversation")
        let uploadID = UUID(uuidString: "00000000-0000-0000-0000-000000000321")!
        let remoteFile = UploadedFile(
            id: "remote-file-321",
            filename: "queued.txt",
            mimeType: "text/plain"
        )
        let upload = PendingUpload(
            id: uploadID,
            profileID: profileID,
            accountID: accountID,
            conversationID: conversationID,
            localURL: URL(fileURLWithPath: "/tmp/queued-upload-321.txt"),
            filename: remoteFile.filename,
            mimeType: remoteFile.mimeType,
            endpoint: "agents",
            endpointType: "custom",
            progress: 1,
            state: .completed,
            remoteIdentifier: remoteFile.id,
            remoteFile: remoteFile
        )
        try await dependencies.cache.save(upload: upload)

        let baseURL = URL(string: "https://chat.example.com")!
        let jar = ProfileCookieJar(
            profileID: profileID,
            baseURL: baseURL,
            secretStore: RepositorySecretStore()
        )
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [RepositoryURLProtocolStub.self]
        configuration.httpShouldSetCookies = false
        let transport = HTTPTransport(
            baseURL: baseURL,
            session: URLSession(configuration: configuration),
            cookieJar: jar
        )
        let authentication = LibreChatProtocol.AuthSession.isolated(transport: transport)
        await authentication.setAuthenticated(
            AuthenticatedSession(accessToken: "token", user: UserAccount(id: accountID))
        )
        let manager = UploadManager(
            profileID: profileID,
            accountID: accountID,
            runtime: LibreChatRuntime(
                cookieJar: jar,
                transport: transport,
                authSession: authentication,
                restClient: RESTClient(transport: transport, authSession: authentication)
            ),
            cache: dependencies.cache
        )
        await manager.restore()

        try await manager.markQueued(ids: [uploadID], conversationID: conversationID)
        var cached = try await dependencies.cache.uploads(profileID: profileID, accountID: accountID)
        XCTAssertEqual(cached.first?.state, .queued)
        XCTAssertEqual(cached.first?.remoteFile, remoteFile)

        try await manager.markUnqueued(ids: [uploadID], conversationID: conversationID)
        cached = try await dependencies.cache.uploads(profileID: profileID, accountID: accountID)
        XCTAssertEqual(cached.first?.state, .completed)
        XCTAssertEqual(cached.first?.remoteFile, remoteFile)

        try await manager.markQueued(ids: [uploadID], conversationID: conversationID, requestID: "turn")
        try await manager.settleServerUploads(requestID: "different", conversationID: conversationID, admitted: true)
        cached = try await dependencies.cache.uploads(profileID: profileID, accountID: accountID)
        XCTAssertEqual(cached.first?.queuedTurnRequestID, "turn")
        XCTAssertEqual(cached.first?.state, .queued)
        try await manager.settleServerUploads(requestID: "turn", conversationID: conversationID, admitted: false)
        cached = try await dependencies.cache.uploads(profileID: profileID, accountID: accountID)
        XCTAssertNil(cached.first?.queuedTurnRequestID)
        XCTAssertEqual(cached.first?.state, .completed)

        try await manager.markQueued(ids: [uploadID], conversationID: conversationID, requestID: "next")
        try await manager.settleServerUploads(requestID: "next", conversationID: conversationID, admitted: true)
        cached = try await dependencies.cache.uploads(profileID: profileID, accountID: accountID)
        XCTAssertEqual(cached.first?.state, .attached)
        XCTAssertEqual(cached.first?.remoteFile, remoteFile)
        await manager.resetAfterCachePurge()
        // The protocol stub's handler is shared static state swapped by the
        // next test; let any already-dispatched callback settle inside this
        // test's handler before yielding the suite.
        try? await Task.sleep(for: .milliseconds(150))
    }
}
