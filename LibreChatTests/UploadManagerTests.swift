import LibreChatDomain
import LibreChatProtocol
import XCTest
import UIKit
@testable import LibreChat

@MainActor
final class UploadManagerTests: XCTestCase {
    override func tearDown() {
        UploadManagerURLProtocolStub.handler = nil
        super.tearDown()
    }

    func testImageUploadAcceptsServerIDThroughMatchingTemporaryID() async throws {
        let recorder = UploadRequestRecorder()
        UploadManagerURLProtocolStub.handler = { request in
            recorder.record(request)
            switch (request.httpMethod, request.url?.path) {
            case ("GET", "/api/files/config"):
                return (Self.response(request, status: 404), Data())
            case ("POST", "/api/files/images"):
                let body = try Self.bodyData(request)
                recorder.captureMultipartBody(body)
                let clientID = try XCTUnwrap(Self.multipartField("file_id", in: body))
                let json = """
                {"file_id":"server-image","temp_file_id":"\(clientID)","filename":"camera.jpg","type":"image/jpeg","width":20,"height":10}
                """
                return (Self.response(request, status: 200), Data(json.utf8))
            case ("POST", "/api/files/usage"):
                return (Self.response(request, status: 200), Data(#"{"held":1}"#.utf8))
            case ("DELETE", "/api/files"):
                return (Self.response(request, status: 200), Data(#"{"message":"deleted"}"#.utf8))
            default:
                XCTFail("Unexpected upload request: \(request.httpMethod ?? "nil") \(request.url?.path ?? "nil")")
                return (Self.response(request, status: 404), Data())
            }
        }
        let context = try await makeManager()

        let staged = try await context.manager.stage(
            data: try imageData(),
            filename: "camera.jpg",
            mimeType: "image/jpeg",
            conversationID: context.conversationID,
            target: ConversationTarget(endpoint: "agents")
        )
        let completed = try await waitForUpload(
            id: staged.id,
            state: .completed,
            context: context
        )

        XCTAssertEqual(completed.remoteIdentifier, "server-image")
        XCTAssertEqual(completed.remoteFile?.temporaryID, staged.id.uuidString)
        XCTAssertEqual(recorder.count(method: "POST", path: "/api/files/images"), 1)
        await context.manager.cancel(id: staged.id)
        await context.manager.resetAfterCachePurge()
    }

    func testLibraryFileAttachesWithoutUploadAndRemovingItKeepsTheStoredFile() async throws {
        let recorder = UploadRequestRecorder()
        UploadManagerURLProtocolStub.handler = { request in
            recorder.record(request)
            switch (request.httpMethod, request.url?.path) {
            case ("GET", "/api/files/config"):
                return (Self.response(request, status: 404), Data())
            case ("POST", "/api/files/usage"):
                return (Self.response(request, status: 200), Data(#"{"held":1}"#.utf8))
            default:
                XCTFail("Unexpected request: \(request.httpMethod ?? "nil") \(request.url?.path ?? "nil")")
                return (Self.response(request, status: 404), Data())
            }
        }
        let context = try await makeManager()
        let file = UploadedFile(id: "library-1", filename: "report.pdf", mimeType: "application/pdf", bytes: 10, source: "local")

        let attached = try await context.manager.attachExisting(
            file,
            conversationID: context.conversationID,
            target: ConversationTarget(endpoint: "agents")
        )
        XCTAssertEqual(attached.state, .completed)
        XCTAssertEqual(attached.remoteFile?.id, "library-1")
        do {
            _ = try await context.manager.attachExisting(
                file,
                conversationID: context.conversationID,
                target: ConversationTarget(endpoint: "agents")
            )
            XCTFail("The same file must not be attached twice")
        } catch is FileUploadRejection {}

        await context.manager.cancel(id: attached.id)
        XCTAssertEqual(recorder.count(method: "DELETE", path: "/api/files"), 0)
        await context.manager.resetAfterCachePurge()
    }

    func testRemovedFileLeavesTheMessageBoxBeforeTheServerAnswers() async throws {
        let recorder = UploadRequestRecorder()
        let answer = DispatchSemaphore(value: 0)
        UploadManagerURLProtocolStub.handler = { request in
            recorder.record(request)
            switch (request.httpMethod, request.url?.path) {
            case ("POST", "/api/files/images"):
                let clientID = try XCTUnwrap(Self.multipartField("file_id", in: try Self.bodyData(request)))
                let json = """
                {"file_id":"6f1c2d3e-4b5a-4c6d-8e7f-9a0b1c2d3e4f","temp_file_id":"\(clientID)","filename":"a.jpg","filepath":"/images/user/a.jpg","source":"local","type":"image/jpeg","width":20,"height":10}
                """
                return (Self.response(request, status: 200), Data(json.utf8))
            case ("DELETE", "/api/files"):
                _ = answer.wait(timeout: .now() + 10)
                return (Self.response(request, status: 200), Data(#"{"message":"deleted"}"#.utf8))
            case ("POST", "/api/files/usage"):
                return (Self.response(request, status: 200), Data(#"{"held":1}"#.utf8))
            default:
                return (Self.response(request, status: 404), Data())
            }
        }
        let context = try await makeManager()
        let staged = try await context.manager.stage(
            data: try imageData(), filename: "a.jpg", mimeType: "image/jpeg",
            conversationID: context.conversationID, target: ConversationTarget(endpoint: "agents")
        )
        _ = try await waitForUpload(id: staged.id, state: .completed, context: context)

        let removal = Task { await context.manager.cancel(id: staged.id) }
        for _ in 0..<500 where recorder.count(method: "DELETE", path: "/api/files") == 0 {
            try await Task.sleep(for: .milliseconds(20))
        }
        let left = await context.manager.pendingUploads(conversationID: context.conversationID)
        XCTAssertTrue(left.isEmpty)

        answer.signal()
        await removal.value
        XCTAssertEqual(recorder.count(method: "DELETE", path: "/api/files"), 1)
        await context.manager.resetAfterCachePurge()
    }

    func testFileOfAMessageOnItsWayStaysAndFollowsTheChatToItsRealAddress() async throws {
        let recorder = UploadRequestRecorder()
        UploadManagerURLProtocolStub.handler = { request in
            recorder.record(request)
            return (Self.response(request, status: 404), Data())
        }
        let context = try await makeManager()
        let session = await context.manager.sessionEpoch
        let file = UploadedFile(id: "stored", filename: "a.jpg", filepath: "/images/a.jpg", mimeType: "image/jpeg", bytes: 10, source: "local")
        let upload = try await context.manager.attachExisting(
            file, conversationID: context.conversationID, target: ConversationTarget(endpoint: "agents")
        )
        let address = ConversationID(rawValue: "real-address")
        let message = UUID()

        await context.manager.beginSending(ids: [upload.id], operation: message)
        await context.manager.cancel(id: upload.id)
        await context.manager.moveUploads(from: context.conversationID, to: address)
        let moved = await context.manager.pendingUploads(conversationID: address)
        XCTAssertEqual(moved.map(\.id), [upload.id])

        await context.manager.endSending(operation: message)
        await context.manager.cancel(id: upload.id)
        let left = await context.manager.pendingUploads(conversationID: address)
        XCTAssertTrue(left.isEmpty)

        // A photo that was still loading when the person signed out.
        await context.manager.resetAfterCachePurge()
        do {
            _ = try await context.manager.stage(
                data: try imageData(), filename: "late.jpg", mimeType: "image/jpeg",
                conversationID: address, target: ConversationTarget(endpoint: "agents"), session: session
            )
            XCTFail("A photo picked before signing out must not be uploaded after it")
        } catch {}
        XCTAssertEqual(recorder.count(method: "POST", path: "/api/files/images"), 0)
        await context.manager.resetAfterCachePurge()
    }

    func testOnlyFilesTheChatCanDrawCountAsPictures() {
        func file(_ type: String?, _ path: String?) -> UploadedFile {
            UploadedFile(id: "f", filename: "f", filepath: path, mimeType: type)
        }
        XCTAssertEqual(file("image/png", "/images/user/a b.png").pictureURL?.path, "/images/user/a b.png")
        XCTAssertNotNil(file("image/webp", "https://files.example.com/a.webp").pictureURL)
        XCTAssertNil(file("image/svg+xml", "/images/a.svg").pictureURL)
        XCTAssertNil(file("image/png", "vectordb").pictureURL)
        XCTAssertNil(file("image/png", nil).pictureURL)
        XCTAssertNil(file("application/pdf", "/uploads/a.pdf").pictureURL)
    }

    func testOpenedPictureIsNamedAfterItsRealFormatAndRemovedAgain() throws {
        // The server can store a JPEG under the old name of a PNG.
        let opened = try XCTUnwrap(PictureFile.write(try imageData(), name: "../holiday.png"))
        XCTAssertEqual(opened.lastPathComponent, "holiday.jpeg")
        PictureFile.remove(opened)
        XCTAssertFalse(FileManager.default.fileExists(atPath: opened.path))
        XCTAssertNil(PictureFile.write(Data("no picture".utf8), name: "a.png"))
    }

    func testLostUploadAcknowledgementReconcilesByTemporaryIDWithoutRepost() async throws {
        let recorder = UploadRequestRecorder()
        UploadManagerURLProtocolStub.handler = { request in
            recorder.record(request)
            switch (request.httpMethod, request.url?.path) {
            case ("GET", "/api/files/config"):
                return (Self.response(request, status: 404), Data())
            case ("POST", "/api/files/images"):
                recorder.captureMultipartBody(try Self.bodyData(request))
                throw URLError(.networkConnectionLost)
            case ("GET", "/api/files"):
                let clientID = try XCTUnwrap(recorder.multipartClientFileID)
                let json = """
                [{"file_id":"recovered-server-image","temp_file_id":"\(clientID)","filename":"camera.jpg","type":"image/jpeg","width":20,"height":10}]
                """
                return (Self.response(request, status: 200), Data(json.utf8))
            case ("POST", "/api/files/usage"):
                return (Self.response(request, status: 200), Data(#"{"held":1}"#.utf8))
            case ("DELETE", "/api/files"):
                return (Self.response(request, status: 200), Data(#"{"message":"deleted"}"#.utf8))
            default:
                return (Self.response(request, status: 404), Data())
            }
        }
        let context = try await makeManager()

        let staged = try await context.manager.stage(
            data: try imageData(),
            filename: "camera.jpg",
            mimeType: "image/jpeg",
            conversationID: context.conversationID,
            target: ConversationTarget(endpoint: "agents")
        )
        let completed = try await waitForUpload(
            id: staged.id,
            state: .completed,
            context: context
        )

        XCTAssertEqual(completed.remoteIdentifier, "recovered-server-image")
        XCTAssertEqual(recorder.count(method: "POST", path: "/api/files/images"), 1)
        XCTAssertEqual(recorder.count(method: "GET", path: "/api/files"), 1)
        await context.manager.cancel(id: staged.id)
        await context.manager.resetAfterCachePurge()
    }

    func testUnresolvedAmbiguousUploadLocksBlindRetry() async throws {
        let recorder = UploadRequestRecorder()
        UploadManagerURLProtocolStub.handler = { request in
            recorder.record(request)
            switch (request.httpMethod, request.url?.path) {
            case ("GET", "/api/files/config"):
                return (Self.response(request, status: 404), Data())
            case ("POST", "/api/files/images"):
                recorder.captureMultipartBody(try Self.bodyData(request))
                return (
                    Self.response(request, status: 200),
                    Data(#"{"file_id":"foreign-server-image","temp_file_id":"foreign-client","filename":"camera.jpg","type":"image/jpeg"}"#.utf8)
                )
            case ("GET", "/api/files"):
                guard recorder.shouldReturnRecovery,
                      let clientID = recorder.multipartClientFileID else {
                    return (Self.response(request, status: 200), Data("[]".utf8))
                }
                let json = """
                [{"file_id":"late-server-image","temp_file_id":"\(clientID)","filename":"camera.jpg","type":"image/jpeg","width":20,"height":10}]
                """
                return (Self.response(request, status: 200), Data(json.utf8))
            default:
                return (Self.response(request, status: 404), Data())
            }
        }
        let context = try await makeManager()

        let staged = try await context.manager.stage(
            data: try imageData(),
            filename: "camera.jpg",
            mimeType: "image/jpeg",
            conversationID: context.conversationID,
            target: ConversationTarget(endpoint: "agents")
        )
        _ = try await waitForUpload(
            id: staged.id,
            state: .deliveryUncertain,
            context: context
        )
        try await context.manager.retry(id: staged.id)
        try await Task.sleep(for: .milliseconds(100))

        XCTAssertEqual(recorder.count(method: "POST", path: "/api/files/images"), 1)
        let cached = try await context.cache.uploads(
            profileID: context.profileID,
            accountID: context.accountID
        )
        XCTAssertEqual(cached.first(where: { $0.id == staged.id })?.state, .deliveryUncertain)
        recorder.enableRecovery()
        try await context.manager.reconcileDelivery(id: staged.id)
        let completed = try await waitForUpload(
            id: staged.id,
            state: .completed,
            context: context
        )
        XCTAssertEqual(completed.remoteIdentifier, "late-server-image")
        XCTAssertEqual(recorder.count(method: "POST", path: "/api/files/images"), 1)
        XCTAssertEqual(recorder.count(method: "GET", path: "/api/files"), 2)
        await context.manager.cancel(id: staged.id)
        await context.manager.resetAfterCachePurge()
    }

    private func makeManager() async throws -> UploadTestContext {
        let dependencies = try AppDependencies(inMemory: true)
        let profileID = ServerProfileID(rawValue: "camera-profile-\(UUID().uuidString)")
        let accountID = AccountID(rawValue: "camera-account")
        let baseURL = try XCTUnwrap(URL(string: "https://upload.example.com"))
        let jar = ProfileCookieJar(
            profileID: profileID,
            baseURL: baseURL,
            secretStore: UploadManagerSecretStore()
        )
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [UploadManagerURLProtocolStub.self]
        configuration.httpShouldSetCookies = false
        let transport = HTTPTransport(
            baseURL: baseURL,
            session: URLSession(configuration: configuration),
            cookieJar: jar
        )
        let auth = LibreChatProtocol.AuthSession.isolated(transport: transport)
        await auth.setAuthenticated(
            AuthenticatedSession(accessToken: "token", user: UserAccount(id: accountID))
        )
        let manager = UploadManager(
            profileID: profileID,
            accountID: accountID,
            runtime: LibreChatRuntime(
                cookieJar: jar,
                transport: transport,
                authSession: auth,
                restClient: RESTClient(transport: transport, authSession: auth)
            ),
            cache: dependencies.cache
        )
        return UploadTestContext(
            manager: manager,
            cache: dependencies.cache,
            profileID: profileID,
            accountID: accountID,
            conversationID: ConversationID(rawValue: "camera-conversation")
        )
    }

    private func imageData() throws -> Data {
        let image = UIGraphicsImageRenderer(size: CGSize(width: 20, height: 10)).image { context in
            UIColor.orange.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 20, height: 10))
        }
        return try XCTUnwrap(image.jpegData(compressionQuality: 0.9))
    }

    private func waitForUpload(
        id: UUID,
        state: PendingUpload.State,
        context: UploadTestContext
    ) async throws -> PendingUpload {
        // Generous budget: reconciliation spans multiple stubbed round trips
        // plus cache writes, which a loaded CI runner can outgrow in 2s.
        for _ in 0..<500 {
            let uploads = try await context.cache.uploads(
                profileID: context.profileID,
                accountID: context.accountID
            )
            if let upload = uploads.first(where: { $0.id == id && $0.state == state }) {
                return upload
            }
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTFail("Upload did not reach \(state.rawValue)")
        throw CocoaError(.coderValueNotFound)
    }

    nonisolated private static func response(_ request: URLRequest, status: Int) -> HTTPURLResponse {
        HTTPURLResponse(
            url: request.url!,
            statusCode: status,
            httpVersion: nil,
            headerFields: ["Content-Type": "application/json"]
        )!
    }

    nonisolated private static func bodyData(_ request: URLRequest) throws -> Data {
        if let body = request.httpBody { return body }
        let stream = try XCTUnwrap(request.httpBodyStream)
        stream.open()
        defer { stream.close() }
        var result = Data()
        var buffer = [UInt8](repeating: 0, count: 4_096)
        while true {
            let count = stream.read(&buffer, maxLength: buffer.count)
            if count < 0 { throw stream.streamError ?? URLError(.cannotDecodeRawData) }
            if count == 0 { return result }
            result.append(buffer, count: count)
        }
    }

    nonisolated private static func multipartField(_ name: String, in body: Data) -> String? {
        let marker = Data("name=\"\(name)\"\r\n\r\n".utf8)
        let lineEnding = Data("\r\n".utf8)
        guard let markerRange = body.range(of: marker) else { return nil }
        let valueStart = markerRange.upperBound
        guard let valueEnd = body[valueStart...].range(of: lineEnding)?.lowerBound else { return nil }
        return String(data: body[valueStart..<valueEnd], encoding: .utf8)
    }
}

private struct UploadTestContext {
    let manager: UploadManager
    let cache: CacheCoordinator
    let profileID: ServerProfileID
    let accountID: AccountID
    let conversationID: ConversationID
}

private actor UploadManagerSecretStore: SecretStore {
    private var values: [String: Data] = [:]

    func data(for key: String) -> Data? { values[key] }
    func set(_ data: Data, for key: String) { values[key] = data }
    func remove(_ key: String) { values[key] = nil }
}

private final class UploadRequestRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var requests: [URLRequest] = []
    private var clientFileID: String?
    private var returnsRecovery = false

    func record(_ request: URLRequest) {
        lock.withLock { requests.append(request) }
    }

    func count(method: String, path: String) -> Int {
        lock.withLock {
            requests.count { $0.httpMethod == method && $0.url?.path == path }
        }
    }

    func captureMultipartBody(_ body: Data) {
        let marker = Data("name=\"file_id\"\r\n\r\n".utf8)
        let lineEnding = Data("\r\n".utf8)
        guard let markerRange = body.range(of: marker),
              let valueEnd = body[markerRange.upperBound...].range(of: lineEnding)?.lowerBound,
              let value = String(data: body[markerRange.upperBound..<valueEnd], encoding: .utf8) else {
            return
        }
        lock.withLock { clientFileID = value }
    }

    func enableRecovery() {
        lock.withLock { returnsRecovery = true }
    }

    var shouldReturnRecovery: Bool {
        lock.withLock { returnsRecovery }
    }

    var multipartClientFileID: String? {
        lock.withLock { clientFileID }
    }
}

private final class UploadManagerURLProtocolStub: URLProtocol {
    nonisolated(unsafe) static var handler: (@Sendable (URLRequest) throws -> (HTTPURLResponse, Data))?

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let handler = Self.handler else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        do {
            let (response, data) = try handler(request)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}
