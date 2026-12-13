import LibreChatDomain
import LibreChatProtocol
import XCTest
@testable import LibreChat

extension ArchitectureTests {
    func testEveryUnsentConversationHasAUniqueLocalIdentity() async throws {
        let (repository, _) = try await makeRepository()
        let target = ConversationTarget(endpoint: "agents", agentID: "agent-1")

        let first = try await repository.createConversation(title: "First", target: target)
        let second = try await repository.createConversation(title: "Second", target: target)

        XCTAssertNotEqual(first.id, second.id)
        XCTAssertTrue(first.id.isLocalDraft)
        XCTAssertTrue(second.id.isLocalDraft)
        XCTAssertEqual(first.id.serverValue, "new")
        XCTAssertEqual(second.id.serverValue, "new")
    }

    func testTargetDiscoveryWalksSavedAgentPagesAndDeduplicatesAgents() async throws {
        RepositoryURLProtocolStub.handler = { request in
            switch request.url?.path {
            case "/api/endpoints":
                return (Self.response(for: request, status: 200), Data(#"{"openAI":{"type":"openAI"},"agents":{"type":"agents"}}"#.utf8))
            case "/api/models":
                return (Self.response(for: request, status: 200), Data(#"{"openAI":["gpt-native"]}"#.utf8))
            case "/api/config":
                return (Self.response(for: request, status: 200), Data("{}".utf8))
            case "/api/agents":
                let components = try XCTUnwrap(URLComponents(url: try XCTUnwrap(request.url), resolvingAgainstBaseURL: false))
                XCTAssertEqual(components.queryItems?.first(where: { $0.name == "requiredPermission" })?.value, "1")
                XCTAssertEqual(components.queryItems?.first(where: { $0.name == "limit" })?.value, "1000")
                let cursor = components.queryItems?.first(where: { $0.name == "cursor" })?.value
                if cursor == nil {
                    return (
                        Self.response(for: request, status: 200),
                        Data(#"{"object":"list","data":[{"id":"agent-one","name":"One"}],"has_more":true,"after":"opaque==cursor"}"#.utf8)
                    )
                }
                XCTAssertEqual(cursor, "opaque==cursor")
                return (
                    Self.response(for: request, status: 200),
                    Data(#"{"object":"list","data":[{"id":"agent-one","name":"One duplicate"},{"id":"agent-two","name":"Two"}],"has_more":false,"after":null}"#.utf8)
                )
            default:
                XCTFail("Unexpected request: \(request.url?.absoluteString ?? "nil")")
                return (Self.response(for: request, status: 404), Data())
            }
        }
        let (repository, _) = try await makeRepository()

        let targets = try await repository.availableChatTargets()

        XCTAssertEqual(targets.filter { $0.target.endpoint == "agents" }.map(\.target.agentID), ["agent-one", "agent-two"])
        XCTAssertTrue(targets.contains { $0.target.endpoint == "openAI" && $0.target.model == "gpt-native" })
    }

    func testTargetCatalogFailsClosedWhenFreshAuthenticatedPolicyFails() async throws {
        RepositoryURLProtocolStub.handler = { request in
            switch request.url?.path {
            case "/api/endpoints":
                return (Self.response(for: request, status: 200), Data(#"{"openAI":{"order":0}}"#.utf8))
            case "/api/models":
                return (Self.response(for: request, status: 200), Data(#"{"openAI":["must-not-escape"]}"#.utf8))
            case "/api/config":
                return (Self.response(for: request, status: 500), Data(#"{"message":"unavailable"}"#.utf8))
            default:
                XCTFail("Unexpected request: \(request.url?.absoluteString ?? "nil")")
                return (Self.response(for: request, status: 404), Data())
            }
        }
        let (repository, _) = try await makeRepository()

        do {
            _ = try await repository.targetCatalog(recentOptionID: nil)
            XCTFail("A fresh authenticated policy failure must not authorize stale endpoint targets")
        } catch let LibreChatProtocolError.httpStatus(status, _, _) {
            XCTAssertEqual(status, 500)
        }
    }

    func testTargetCatalogChecksNonsecretUserKeyExpiryBeforeExposingEndpoint() async throws {
        RepositoryURLProtocolStub.handler = { request in
            switch request.url?.path {
            case "/api/endpoints":
                return (
                    Self.response(for: request, status: 200),
                    Data(#"{"bedrock":{"order":0,"userProvideBearerToken":true}}"#.utf8)
                )
            case "/api/models":
                return (Self.response(for: request, status: 200), Data(#"{"bedrock":["nova"]}"#.utf8))
            case "/api/config":
                return (Self.response(for: request, status: 200), Data(#"{"interface":{"modelSelect":true}}"#.utf8))
            case "/api/keys":
                let components = try XCTUnwrap(URLComponents(
                    url: try XCTUnwrap(request.url),
                    resolvingAgainstBaseURL: false
                ))
                XCTAssertEqual(components.queryItems?.first(where: { $0.name == "name" })?.value, "bedrock")
                return (Self.response(for: request, status: 200), Data(#"{"expiresAt":"never"}"#.utf8))
            default:
                XCTFail("Unexpected request: \(request.url?.absoluteString ?? "nil")")
                return (Self.response(for: request, status: 404), Data())
            }
        }
        let (repository, _) = try await makeRepository()

        let snapshot = try await repository.targetCatalog(recentOptionID: nil)

        XCTAssertEqual(snapshot.profileID, ServerProfileID(rawValue: "profile"))
        XCTAssertEqual(snapshot.accountID, AccountID(rawValue: "account"))
        XCTAssertEqual(snapshot.agentDiscoveryStatus, .notSupported)
        XCTAssertEqual(snapshot.options.map(\.id), ["endpoint:bedrock:nova"])
        XCTAssertEqual(snapshot.effectiveDefaultOptionID, "endpoint:bedrock:nova")
    }

    func testTargetCatalogAgentPermissionDenialFailsClosedWithTypedEvidence() async throws {
        RepositoryURLProtocolStub.handler = { request in
            switch request.url?.path {
            case "/api/endpoints":
                return (Self.response(for: request, status: 200), Data(#"{"agents":{"order":0}}"#.utf8))
            case "/api/models":
                return (Self.response(for: request, status: 200), Data(#"{}"#.utf8))
            case "/api/config":
                return (
                    Self.response(for: request, status: 200),
                    Data(#"{"modelSpecs":{"enforce":true,"list":[{"name":"ephemeral","preset":{"endpoint":"agents","agent_id":"ephemeral"}}]}}"#.utf8)
                )
            case "/api/agents":
                return (Self.response(for: request, status: 403), Data(#"{"message":"forbidden"}"#.utf8))
            default:
                XCTFail("Unexpected request: \(request.url?.absoluteString ?? "nil")")
                return (Self.response(for: request, status: 404), Data())
            }
        }
        let (repository, _) = try await makeRepository()

        let snapshot = try await repository.targetCatalog(recentOptionID: nil)

        XCTAssertTrue(snapshot.options.isEmpty)
        XCTAssertEqual(snapshot.agentDiscoveryStatus, .permissionDenied)
        XCTAssertTrue(snapshot.warnings.contains(.agentPermissionDenied))
    }
}
