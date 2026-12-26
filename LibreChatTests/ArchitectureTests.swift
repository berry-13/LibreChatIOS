import LibreChatDomain
import LibreChatProtocol
import XCTest
@testable import LibreChat

@MainActor
final class ArchitectureTests: XCTestCase {
    func makeRepository(
        eventStreamTransport: (any EventStreamTransport)? = nil,
        dependencies suppliedDependencies: AppDependencies? = nil,
        capabilities suppliedCapabilities: ServerCapabilities? = nil,
        generationStartSleep: @escaping @Sendable (Duration) async throws -> Void = { _ in }
    ) async throws -> (LibreChatRepository, GenerationHandle) {
        let dependencies: AppDependencies
        if let suppliedDependencies {
            dependencies = suppliedDependencies
        } else {
            dependencies = try AppDependencies(inMemory: true)
        }
        let baseURL = URL(string: "https://chat.example.com")!
        let account = UserAccount(id: AccountID(rawValue: "account"))
        let profile = ServerProfile(
            id: ServerProfileID(rawValue: "profile"),
            baseURL: baseURL,
            displayName: "Test",
            accountIdentifier: account.id,
            capabilities: suppliedCapabilities ?? ServerCapabilities(generation: .resumable(version: 2))
        )
        let jar = ProfileCookieJar(
            profileID: profile.id,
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
        await authentication.setAuthenticated(AuthenticatedSession(accessToken: "token", user: account))
        let runtime = LibreChatRuntime(
            cookieJar: jar,
            transport: transport,
            authSession: authentication,
            restClient: RESTClient(transport: transport, authSession: authentication)
        )
        let repository = LibreChatRepository(
            profile: profile,
            runtime: runtime,
            cache: dependencies.cache,
            eventStreamTransport: eventStreamTransport,
            generationStartSleep: generationStartSleep
        )
        let handle = GenerationHandle(
            profileID: profile.id,
            accountID: account.id,
            clientRequestID: UUID(),
            streamID: "conversation",
            conversationID: ConversationID(rawValue: "conversation"),
            generationCreatedAt: 1000,
            protocolVersion: 2
        )
        return (repository, handle)
    }

    func makeInteractionChatModel(
        handle: GenerationHandle,
        repository: ChatFeatureRepositoryDouble,
        onUnauthorized: @escaping @MainActor () async -> Void = {}
    ) -> ChatModel {
        ChatModel(
            conversation: Conversation(
                id: handle.conversationID,
                title: "Interaction",
                target: ConversationTarget(endpoint: "agents", agentID: "agent")
            ),
            profileID: handle.profileID,
            accountID: handle.accountID,
            repository: repository,
            uploadManager: nil,
            canGenerate: { true },
            compatibilityWarning: { nil },
            onUnauthorized: onUnauthorized,
            onConversationIdentityChanged: { _, _ in }
        )
    }

    func assertUnsupported(
        _ operation: () async throws -> Void,
        file: StaticString = #filePath,
        line: UInt = #line
    ) async {
        do {
            try await operation()
            XCTFail("Expected a local unsupported-input error", file: file, line: line)
        } catch let error as LibreChatProtocolError {
            guard case .unsupported = error else {
                return XCTFail("Expected unsupported, got \(error)", file: file, line: line)
            }
        } catch {
            XCTFail("Expected LibreChatProtocolError, got \(error)", file: file, line: line)
        }
    }

    nonisolated static func response(
        for request: URLRequest,
        status: Int,
        headers: [String: String] = [:]
    ) -> HTTPURLResponse {
        HTTPURLResponse(
            url: request.url!,
            statusCode: status,
            httpVersion: "HTTP/1.1",
            headerFields: ["Content-Type": "application/json"].merging(headers) { _, new in new }
        )!
    }

    nonisolated static func bodyData(for request: URLRequest) throws -> Data {
        if let body = request.httpBody { return body }
        let stream = try XCTUnwrap(request.httpBodyStream)
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4_096)
        while true {
            let count = stream.read(&buffer, maxLength: buffer.count)
            if count == 0 { return data }
            if count < 0 { throw stream.streamError ?? URLError(.cannotDecodeRawData) }
            data.append(buffer, count: count)
        }
    }
}
