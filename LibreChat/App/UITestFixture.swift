#if DEBUG
import SwiftUI
import Foundation
import os
import LibreChatDomain
import LibreChatProtocol

/// Deterministic, process-local data for UI tests. This type is only compiled
/// into Debug builds and is reachable only through `-ui-test-fixtures`.
@MainActor
struct UITestFixture {
    let profile: ServerProfile
    let session: AuthenticatedSession

    static let standard: UITestFixture = {
        let env = ProcessInfo.processInfo.environment
        let isPreview = UIPreviewServer.current != nil
        let profile = ServerProfile(
            id: ServerProfileID(rawValue: "ui-test-profile"),
            baseURL: URL(string: "https://ui-test.invalid")!,
            displayName: isPreview ? (env["PREVIEW_SERVER_NAME"] ?? "UI Test Server") : "UI Test Server",
            accountIdentifier: AccountID(rawValue: "ui-test-account"),
            trustPolicy: .system
        )
        let user = UserAccount(
            id: AccountID(rawValue: "ui-test-account"),
            name: isPreview ? "Alex"
                : env["FIXTURE_LONG_NAME"] == "1"
                ? "Alexandra Maria Elizabeth Montgomery de la Cruz" : "UI Test User",
            email: isPreview ? env["PREVIEW_USER_EMAIL"] : nil,
            role: isPreview ? (env["PREVIEW_USER_ROLE"] ?? "USER") : "USER"
        )
        return UITestFixture(
            profile: profile,
            session: AuthenticatedSession(accessToken: "ui-test-token", user: user)
        )
    }()

    static func runtime(profile: ServerProfile, cache: CacheCoordinator) -> ProfileRuntime {
        let secrets = UITestFixtureSecretStore()
        let cookieJar = ProfileCookieJar(
            profileID: profile.id,
            baseURL: profile.baseURL,
            secretStore: secrets
        )
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.httpCookieStorage = nil
        configuration.protocolClasses = [UITestFixtureURLProtocol.self]
        let session = URLSession(configuration: configuration)
        let transport = HTTPTransport(
            baseURL: profile.baseURL,
            session: session,
            cookieJar: cookieJar
        )
        let authSession = AuthSession(transport: transport)
        let restClient = RESTClient(transport: transport, authSession: authSession)
        let runtime = LibreChatRuntime(
            cookieJar: cookieJar,
            transport: transport,
            authSession: authSession,
            restClient: restClient
        )
        let repository = LibreChatRepository(
            profile: profile, runtime: runtime, cache: cache,
            eventStreamTransport: URLSessionEventStreamTransport(session: session)
        )
        return ProfileRuntime(profile: profile, protocolRuntime: runtime, repository: repository)
    }
}

private actor UITestFixtureSecretStore: SecretStore {
    private var values: [String: Data] = [:]

    func data(for key: String) async throws -> Data? { values[key] }
    func set(_ data: Data, for key: String) async throws { values[key] = data }
    func remove(_ key: String) async throws { values.removeValue(forKey: key) }
}

/// A URLProtocol with an allowlist of static local responses. Unhandled paths
/// return a local 404; no request can escape to a real server.
private final class UITestFixtureURLProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }

    /// The loading system hands custom protocols a request whose `httpBody`
    /// was converted into a one-shot `httpBodyStream`; materialize it back so
    /// fixture handlers can keep reading `httpBody`.
    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        var request = request
        if request.httpBody == nil, let stream = request.httpBodyStream {
            stream.open()
            defer { stream.close() }
            var data = Data()
            var buffer = [UInt8](repeating: 0, count: 4_096)
            while true {
                let count = stream.read(&buffer, maxLength: buffer.count)
                if count <= 0 { break }
                data.append(buffer, count: count)
            }
            request.httpBody = data
        }
        return request
    }

    override func startLoading() {
        if ["/api/presets", "/api/schedules"].contains(request.url?.path ?? ""), ParityAudit.current?.loading == true { return }
        if let server = UIPreviewServer.current, startPreview(server) { return }
        let payload = UITestFixtureResponse.payload(for: request)
        let response = HTTPURLResponse(
            url: request.url ?? URL(string: "https://ui-test.invalid")!,
            statusCode: payload.statusCode,
            httpVersion: "HTTP/1.1",
            headerFields: ["Content-Type": payload.contentType]
        )!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: payload.data)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() { isCancelled.withLock { $0 = true } }

    private let isCancelled = OSAllocatedUnfairLock(initialState: false)

    private func startPreview(_ server: UIPreviewServer) -> Bool {
        if let streamID = server.streamID(for: request) {
            respond(status: 200, contentType: "text/event-stream")
            DispatchQueue.global(qos: .userInitiated).async { [self] in
                for frame in server.frames(streamID: streamID) {
                    Thread.sleep(forTimeInterval: frame.delay)
                    if isCancelled.withLock({ $0 }) { return }
                    guard server.deliver(streamID: streamID, frame: frame) else { break }
                    client?.urlProtocol(self, didLoad: frame.data)
                }
                client?.urlProtocol(self, didLoad: server.finish(streamID: streamID).data)
                client?.urlProtocolDidFinishLoading(self)
            }
            return true
        }
        if server.isUnreachable(request) {
            client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
            return true
        }
        guard let answer = server.response(for: request) else { return false }
        let status = answer.status
        let picture = answer.body as? Data
        let data = picture ?? (try! JSONSerialization.data(withJSONObject: answer.body))
        DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + server.delay(for: request)) { [self] in
            if isCancelled.withLock({ $0 }) { return }
            respond(status: status, contentType: picture == nil ? "application/json" : "image/jpeg")
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        }
        return true
    }

    private func respond(status: Int, contentType: String) {
        let response = HTTPURLResponse(
            url: request.url ?? URL(string: "https://ui-test.invalid")!, statusCode: status,
            httpVersion: "HTTP/1.1", headerFields: ["Content-Type": contentType]
        )!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
    }
}

private enum UITestFixtureResponse {
    private static let fileState = UITestFixtureFileState()
    private static let agentState = UITestFixtureAgentState()
    private static let presetState = UITestFixturePresetState()

    struct Payload {
        let statusCode: Int
        let data: Data
        let contentType: String

        init(statusCode: Int, data: Data, contentType: String = "application/json") {
            self.statusCode = statusCode
            self.data = data
            self.contentType = contentType
        }
    }

    static func payload(for request: URLRequest) -> Payload {
        let path = request.url?.path ?? ""
        if path == "/api/agents/responses/resp_demo/review" {
            if request.httpMethod == "POST" {
                return success(["responseId": "resp_demo", "actionId": "day", "intentId": "choice", "status": "queued"])
            }
            let action: [String: Any] = [
                "actionId": "day", "streamId": "demo", "conversationId": "planning",
                "expiresAt": 4102444800000,
                "payload": ["type": "ask_user_question", "question": ["question": "Which day should I use?"]] as [String: Any]
            ]
            return success(["responseId": "resp_demo", "status": "in_progress", "oauth": [String](),
                            "canSubmitDecision": true, "pendingAction": action] as [String: Any])
        }
        if path.hasPrefix("/api/channels/links/") {
            let item: [String: Any] = ["linkId": "demo", "revision": "1", "scopeType": "channel",
                "state": "active", "workspaceName": "Product planning", "actorHandle": "Alex",
                "channelName": "release-announcements", "expiresAtMs": 4102444800000]
            return success(["provider": String(path.split(separator: "/").last ?? ""), "items": [item]] as [String: Any])
        }
        switch path {
        case "/api/channels/discord/apps":
            return success(["applications": [["applicationId": "123", "revision": "1", "name": "Planning assistant"]]])
        case "/api/channels/discord/guilds":
            return success(["guilds": [["installationId": "456", "name": "Engineering", "state": "active", "revision": "1"]]])
        case "/api/channels/workspaces":
            let team: [String: Any] = ["workspaceId": "team", "teamName": "Engineering", "revision": "1",
                                       "status": "active", "canManageBot": true]
            return success(["workspaces": [team], "configured": true, "canManage": true] as [String: Any])
        case "/api/channels/workspaces/apps":
            let app = ["appId": "demo", "clientId": "demo", "name": "Planning assistant", "revision": "1"]
            return success(["apps": [app], "configured": true, "canManage": true] as [String: Any])
        case "/api/channels/discord/agents/demo/bindings": return success(["bindings": [String]()])
        case "/api/agents/demo/channels": return success([String]())
        case "/api/permissions/eventConnection/roles":
            return success([["accessRoleId": "eventConnection_owner", "name": "Owner"],
                            ["accessRoleId": "eventConnection_viewer", "name": "Viewer"]])
        case "/api/permissions/eventConnection/source":
            return success(["principals": [["id": "alex", "type": "user", "name": "Alex",
                                             "accessRoleId": "eventConnection_owner"]]])
        case "/api/agents/events/activity":
            return success(["activity": [["id": "delivery", "type": "linear.issue.update", "actor": "Alex",
                "receivedAt": "2026-12-20T08:30:00.000Z", "label": "Schedule the release", "outcome": "started"]]])
        case "/api/agents/events/subscriptions":
            let subscription: [String: Any] = ["id": "plan", "agentId": "Planning assistant", "connection": "team",
                "events": ["linear.issue.create", "linear.issue.update"], "prompt": "Summarize changes.",
                "revision": 1, "enabled": true, "actors": "write", "filters": ["teams": ["ENG"]]]
            return success(["subscriptions": [subscription]])
        case "/api/agents/events/connections":
            let shape: [String: Any] = ["filters": ["teams", "labels", "states"], "watch": false,
                                        "conditions": true, "bots": false, "actors": ["write", "any"]]
            return success(["connections": [["id": "team", "provider": "linear", "status": "active",
                                              "account": "Engineering", "shape": shape] as [String: Any]]])
        case "/api/agents/events/watches":
            return success(["watches": [["id": "one", "conversationId": "planning",
                "label": "example/mobile#18", "expiresAt": "2027-01-20T08:30:00.000Z"]]])
        case "/api/schedules/runs/live/stop":
            return success(["conversationId": "planning", "paused": true, "expiresAt": 4102444800000,
                            "stopRef": UUID().uuidString] as [String: Any])
        case "/api/schedules/runs/live/pause":
            return success(["conversationId": "planning", "agentId": "demo", "actionId": "day",
                "generationCreatedAt": 1797408000000, "expiresAt": 4102444800000,
                "approvalRef": UUID().uuidString, "streamRef": UUID().uuidString,
                "payload": ["type": "ask_user_question", "question": ["question": "Which day should I use?"]] as [String: Any]
            ] as [String: Any])
        default: break
        }
        if path.hasPrefix("/api/agents/events/setup/"), let audit = ParityAudit.current {
            switch path {
            case "/api/agents/events/setup/access":
                return success(["read": true, "manage": audit.state != "reader"])
            case "/api/agents/events/setup/sources":
                let source: [String: Any] = ["id": "builds", "name": "Build notifications", "status": "active",
                                             "access": ["permissions": audit.state == "reader" ? 1 : 15,
                                                        "resourceId": "source"] as [String: Any],
                                             "rotating": false, "url": "https://example.org/in/builds"]
                return success(["configured": true, "limit": 4, "sources": [source]] as [String: Any])
            case "/api/agents/events/setup/connections":
                let account: [String: Any] = ["id": "team", "provider": "linear", "status": "active",
                                              "account": ["name": "Product planning"]]
                return success(["connections": [account], "tokens": false] as [String: Any])
            default: return Payload(statusCode: 404, data: Data())
            }
        }
        if path == "/api/projects", ParityAudit.current?.screen == "schedules" {
            return success(["projects": [["_id": "launch", "name": "Product launch", "conversationCount": 2]]])
        }
        if path == "/api/schedules/digest/mcp-consent" || path == "/api/agents/events/subscriptions/plan/grant" {
            return success([
                "state": "active", "revision": "example", "everything": false, "approval": true,
                "offer": ["digest": "example", "maxLifetimeHours": 24],
                "tools": ["offered": ["Search files", "Read calendar"], "allowed": ["Search files"]],
                "targets": [], "changed": [:], "asking": [:], "allowed": [:]
            ])
        }
        if path.hasPrefix("/api/schedules"), let audit = ParityAudit.current {
            if audit.failed { return Payload(statusCode: 503, data: Data()) }
            if path == "/api/schedules/runs", audit.state == "live" {
                return success(["runs": [["id": "live", "scheduleId": "weekly", "scheduledFor": "2026-12-21T08:30:00Z",
                    "status": "requires_action", "conversationId": "planning"]]])
            }
            if path == "/api/schedules/runs" {
                return success(["runs": [
                    ["id": "run", "scheduleId": "digest", "scheduledFor": "2026-12-21T08:30:00Z",
                     "status": "success", "durationMs": 25400, "conversationId": "planning"],
                    ["id": "previous", "scheduleId": "deleted", "scheduledFor": "2026-12-18T07:15:00Z",
                     "status": "skipped_overlap"]
                ]])
            }
            if path == "/api/schedules/digest/run" {
                return success(["status": "started", "scheduleId": "digest", "conversationId": "planning"])
            }
            let digest: [String: Any] = [
                "id": "digest", "name": "Morning briefing", "enabled": true, "configRevision": 3,
                "agent_id": "agent_fixture_existing", "chatProjectId": "launch", "prompt": "Summarize deadlines for the product launch.",
                "cadence": ["frequency": "weekdays", "hour": 9, "minute": 30], "timezone": "Europe/Rome",
                "target": "new", "nextRunAt": "2026-12-22T08:30:00.000Z", "runCount": 17, "failureCount": 0,
                "lastRun": ["status": "success", "firedAt": "2026-12-21T08:30:00Z", "conversationId": "planning"]
            ]
            var weekly = digest
            weekly["id"] = "weekly"
            weekly["name"] = "Friday project review and planning for next week"
            weekly["cadence"] = ["frequency": "weekly", "hour": 15, "minute": 0, "daysOfWeek": [5]]
            weekly["enabled"] = false
            if audit.state == "live" { weekly["target"] = "fixed"; weekly["conversationId"] = "planning" }
            return success(["schedules": audit.empty ? [] : [digest, weekly],
                            "limits": ["fixed": true, "codeWorkspaces": true, "mcpConsent": true,
                                       "placeholders": true, "minIntervalMinutes": 60, "maxPerUser": 10]])
        }
        if path == "/api/presets", let audit = ParityAudit.current {
            if audit.empty { return success([]) }
            if audit.failed { return Payload(statusCode: 503, data: Data()) }
        }
        // Library deletion moves the file to Trash; the trashed file leaves
        // the catalog, which the app verifies afterwards.
        if request.httpMethod == "POST", path.hasPrefix("/api/files/trash/") {
            fileState.deleteBudgetFile()
            return Payload(statusCode: 204, data: Data())
        }
        if request.httpMethod == "POST", path == "/api/presets",
           let data = request.httpBody,
           let body = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            // Echo only the small native-safe shape. This keeps the UI fixture
            // honest: accidental default/order/tool fields are not needed to
            // make the create flow pass.
            let allowedKeys = [
                "presetId", "title", "endpoint", "endpointType", "model",
                "agent_id", "assistant_id", "spec", "promptPrefix"
            ]
            let response = Dictionary(uniqueKeysWithValues: allowedKeys.compactMap { key in
                body[key].map { (key, $0) }
            })
            presetState.install(response)
            return Payload(statusCode: 201, data: json(response))
        }
        if request.httpMethod == "POST", path == "/api/agents",
           let data = request.httpBody,
           let body = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let name = body["name"] as? String,
           let provider = body["provider"] as? String,
           let model = body["model"] as? String,
           body["tools"] as? [String] == [] {
            let created: [String: Any] = [
                "id": "agent_fixture_created",
                "_id": "507f1f77bcf86cd799439011",
                "name": name,
                "description": body["description"] as? String ?? "",
                "category": body["category"] as? String ?? "",
                "provider": provider,
                "model": model,
                "isEditable": true
            ]
            agentState.install(created)
            return Payload(statusCode: 201, data: json(created))
        }
        if request.httpMethod == "GET", path == "/api/agents/agent_fixture_created/expanded",
           let created = agentState.createdAgent {
            return success(created)
        }
        return switch path {
        case "/api/auth/refresh":
            success([
                "token": "ui-test-token",
                "user": [
                    "_id": "ui-test-account",
                    "name": "UI Test User",
                    "role": "USER"
                ]
            ])
        case "/api/config":
            success([
                "appTitle": "LibreChat UI Tests",
                "agentEventsEnabled": ["event-setup", "events", "watches"].contains(ParityAudit.current?.screen ?? ""),
                "emailLoginEnabled": true,
                "endpoints": [
                    "openAI": ["type": "openAI", "name": "OpenAI"],
                    "agents": ["type": "agents", "name": "Agents"]
                ],
                "interface": [
                    "schedules": ParityAudit.current?.screen == "schedules",
                    "modelSelect": true,
                    "presets": true,
                    "temporaryChat": true,
                    "temporaryChatRetention": 24
                ]
            ])
        case "/api/roles/USER":
            success([
                "name": "USER",
                "permissions": [
                    "AGENT_EVENTS": ["USE": true, "CREATE": true],
                    "PEOPLE_PICKER": ["VIEW_USERS": true, "VIEW_GROUPS": true],
                    "SCHEDULES": ["USE": true, "CREATE": ParityAudit.current?.state != "reader"],
                    "TEMPORARY_CHAT": ["USE": true],
                    "AGENTS": ["USE": true, "CREATE": true]
                ]
            ])
        case "/api/endpoints":
            success([
                "openAI": ["type": "openAI", "name": "OpenAI"],
                "agents": ["type": "agents", "name": "Agents", "disableBuilder": false]
            ])
        case "/api/models":
            success(["openAI": ["fixture-model", "fixture-model-2"]])
        case "/api/categories":
            success([["value": "research", "label": "Research"]])
        case "/api/presets":
            success(presetState.createdPresets + [
                [
                    "presetId": "preset-fixture",
                    "title": "Research mode",
                    "defaultPreset": true,
                    "endpoint": "openAI",
                    "model": "fixture-model-2",
                    "promptPrefix": "Use concise primary-source citations."
                ],
                [
                    "presetId": "preset-blocked",
                    "title": "Unsupported tuning",
                    "endpoint": "openAI",
                    "model": "fixture-model",
                    "temperature": 0.2
                ]
            ])
        case "/api/agents":
            success(agentState.catalog())
        case "/api/convos":
            success([conversation])
        case "/api/convos/fixture-conversation":
            success(conversation)
        case "/api/messages":
            success([
                "messages": [searchResult],
                "nextCursor": NSNull()
            ])
        case "/api/messages/fixture-conversation":
            success(history)
        case "/api/files/file-fixture-budget/preview":
            success([
                "file_id": "file-fixture-budget",
                "status": "ready",
                "text": "Budget preview fixture",
                "textFormat": "text"
            ])
        case "/api/files/download/ui-test-account/file-fixture-budget":
            Payload(
                statusCode: 200,
                data: Data("fixture pdf bytes".utf8),
                contentType: "application/octet-stream"
            )
        case "/api/files":
            success(fileState.catalog)
        case "/api/agents/chat/active":
            success(["activeJobIds": []])
        default:
            Payload(statusCode: 404, data: json(["message": "No UI test fixture for this route."]))
        }
    }

    private static var budgetFile: [String: Any] {
        [
                    "file_id": "file-fixture-budget",
                    "filename": "Budget.pdf",
                    "filepath": "/fixture/budget.pdf",
                    "bytes": 2_048,
                    "type": "application/pdf",
                    "context": "message_attachment",
                    "source": "s3",
                    "embedded": true,
                    "createdAt": "2026-01-01T00:00:00Z",
                    "updatedAt": "2026-01-02T00:00:00Z"
        ]
    }

    private static var photoFile: [String: Any] {
        [
                    "file_id": "file-fixture-photo",
                    "filename": "Reference photo.jpg",
                    "filepath": "/fixture/reference-photo.jpg",
                    "bytes": 4_096,
                    "type": "image/jpeg",
                    "context": "message_attachment",
                    "source": "local",
                    "embedded": false,
                    "width": 800,
                    "height": 600,
                    "createdAt": "2026-01-03T00:00:00Z",
                    "updatedAt": "2026-01-03T00:00:00Z"
        ]
    }

    private static var history: [[String: Any]] {
        var messages = (1...20).map { message(index: $0) }
        messages.append([
            "messageId": "fixture-search-branch-user",
            "conversationId": "fixture-conversation",
            "parentMessageId": "fixture-message-20",
            "text": "Alternate branch question",
            "sender": "User",
            "isCreatedByUser": true,
            "endpoint": "openAI",
            "model": "fixture-model",
            "createdAt": "2026-01-01T00:00:00Z"
        ])
        messages.append(searchResult)
        messages.append(contentsOf: (21...80).map { message(index: $0) })
        return messages
    }

    private static func message(index: Int) -> [String: Any] {
            var message: [String: Any] = [
                "messageId": "fixture-message-\(index)",
                "conversationId": "fixture-conversation",
                "text": index == 78
                    ? """
                    Fixture message 078
                    :::artifact{identifier="fixture-notes" type="text/markdown" title="Fixture artifact"}
                    # Native artifact workspace
                    This stays native and readable.
                    :::
                    """
                    : String(format: "Fixture message %03d", index),
                "sender": index.isMultiple(of: 2) ? "Assistant" : "User",
                "isCreatedByUser": !index.isMultiple(of: 2),
                "endpoint": "openAI",
                "model": "fixture-model",
                "createdAt": "2026-01-01T00:00:00Z"
            ]
            if index > 1 {
                message["parentMessageId"] = "fixture-message-\(index - 1)"
            }
            return message
    }

    private static var searchResult: [String: Any] {
        [
            "messageId": "fixture-search-match",
            "conversationId": "fixture-conversation",
            "parentMessageId": "fixture-search-branch-user",
            "title": "Fixture conversation",
            "text": "Exact branch search match",
            "sender": "Assistant",
            "isCreatedByUser": false,
            "endpoint": "openAI",
            "model": "fixture-model",
            "createdAt": "2026-01-01T00:00:00Z"
        ]
    }

    private static var conversation: [String: Any] {
        [
            "conversationId": "fixture-conversation",
            "title": "Fixture conversation",
            "endpoint": "openAI",
            "endpointType": "openAI",
            "model": "fixture-model",
            "updatedAt": "2026-01-01T00:00:00Z",
            "isArchived": false
        ]
    }

    private static func success(_ value: Any) -> Payload {
        Payload(statusCode: 200, data: json(value))
    }

    private static func json(_ value: Any) -> Data {
        // All values are source-controlled literals, so serialization failure
        // is a test fixture programming error rather than runtime input.
        try! JSONSerialization.data(withJSONObject: value, options: [])
    }

    private final class UITestFixtureFileState: @unchecked Sendable {
        private let lock = NSLock()
        private var budgetWasDeleted = false

        var catalog: [[String: Any]] {
            lock.withLock {
                budgetWasDeleted ? [photoFile] : [budgetFile, photoFile]
            }
        }

        func deleteBudgetFile() {
            lock.withLock { budgetWasDeleted = true }
        }
    }

    private final class UITestFixturePresetState: @unchecked Sendable {
        private let lock = NSLock()
        private var presets: [[String: Any]] = []

        var createdPresets: [[String: Any]] {
            lock.withLock { presets }
        }

        func install(_ preset: [String: Any]) {
            lock.withLock { presets.append(preset) }
        }
    }

    private final class UITestFixtureAgentState: @unchecked Sendable {
        private let lock = NSLock()
        private var created: [String: Any]?

        var createdAgent: [String: Any]? {
            lock.withLock { created }
        }

        func install(_ agent: [String: Any]) {
            lock.withLock { created = agent }
        }

        func catalog() -> [String: Any] {
            lock.withLock {
                var rows: [[String: Any]] = [[
                    "id": "agent_fixture_existing",
                    "_id": "507f1f77bcf86cd799439010",
                    "name": "Fixture analyst",
                    "avatar": ["filepath": "/images/missing.png"],
                    "description": "Existing deterministic saved agent",
                    "provider": "openAI",
                    "model": "fixture-model",
                    "isEditable": true
                ]]
                if let created { rows.insert(created, at: 0) }
                return ["data": rows, "has_more": false]
            }
        }
    }
}
#endif

#if DEBUG
/// Only reachable in the process-local fixture runtime. No microphone,
/// Microsoft account, or external provider is needed for these previews.
struct ParityAudit: Sendable {
    let screen: String
    let state: String
    var loading: Bool { state == "loading" }
    var empty: Bool { state == "empty" }
    var failed: Bool { state == "error" }
    let failure = "Couldn’t reach the server. Check your connection and try again."

    static let current: Self? = {
        let process = ProcessInfo.processInfo
        guard process.arguments.contains("-ui-test-fixtures"),
              let screen = process.environment["AUDIT_SCREEN"] else { return nil }
        return Self(screen: screen, state: process.environment["AUDIT_STATE"] ?? "ready")
    }()

    var startup: StartupConfigDTO {
        var config = decode(StartupConfigDTO.self, """
        {"interface":{"parameters":true},"sharePointFilePickerEnabled":true,
         "sharePointBaseUrl":"https://demo.sharepoint.com",
         "sharePointPickerSharePointScope":"https://demo.sharepoint.com/AllSites.Read"}
        """)
        config.langfuseConnectionAccess = true
        config.langfusePromptSyncAccess = true
        config.langfusePromptManageAccess = true
        return config
    }

    private func decode<T: Decodable>(_ type: T.Type, _ json: String) -> T {
        // A broken fixture must fail the capture instead of showing an empty page.
        try! JSONDecoder().decode(type, from: Data(json.utf8))
    }

    var prompt: PromptManagementDetail {
        let group = PromptGroupID(rawValue: "planning")
        let current = PromptVersionID(rawValue: "current")
        return PromptManagementDetail(group: .init(
            id: group, name: "Quarterly project planning", summary: "Review delivery dates and milestones.",
            category: "Planning", productionVersionID: current
        ), versions: empty ? [] : [
            .init(id: current, groupID: group, text: "Summarize the next milestones.", kind: .text, createdAt: .now),
            .init(id: .init(rawValue: "prior"), groupID: group,
                  text: "List the decisions needed for {{project}} before the next quarterly review.",
                  kind: .text, createdAt: .now.addingTimeInterval(-86400))
        ])
    }

    var grant: KeyGrantDraft {
        let json = empty ? #"{"state":"missing","targets":[],"allowed":{},"changed":{}}"# : """
        {"state":"changed","targets":[{
          "resource":{"serverName":"docs","url":"https://example.org","credentialMode":"anonymous","scopes":[]},
          "permittedTools":[{"tools":["sys__all__sys","read","write_project_documents"]}]
        }],"allowed":{"docs":["read"]},"changed":{"docs":["write_project_documents"]},
        "offer":{"digest":"offer","maxLifetimeHours":3}}
        """
        return KeyGrantDraft(grant: decode(KeyMCPGrant.self, json))
    }

    var grantAgent: KeyGrantAgent {
        decode(KeyGrantAgent.self, #"{"id":"planner","name":"Project planning assistant"}"#)
    }

    var catalog: LangfusePage {
        if empty { return decode(LangfusePage.self, #"{"items":[],"meta":{"page":1,"totalPages":1}}"#) }
        return decode(LangfusePage.self, """
        {"items":[{"name":"Quarterly planning","type":"text","versions":[1,2],
        "labels":["production"],"tags":["project"]}],"meta":{"page":1,"totalPages":2}}
        """)
    }

    var revision: LangfusePrompt {
        decode(LangfusePrompt.self, """
        {"name":"Quarterly planning","version":2,"labels":["production"],
        "prompt":"List the deadlines for each project in the attached report."}
        """)
    }

    var turn: ServerQueuedTurn {
        let text = "Review the quarterly delivery report"
        let receipt = QueuedTurnReceipt(
            queuedTurnID: "turn", clientRequestID: "request", conversationID: "planning",
            parentMessageID: "answer", text: text, fileIDs: ["one", "two", "three"],
            status: .queued, revision: 1, position: 1, createdAt: "", updatedAt: ""
        )
        return .init(id: "turn", text: text,
                     state: failed ? .rejected(message: failure) : (loading ? .sending : .held(receipt)),
                     pendingFileCount: 3)
    }

    var status: LangfuseStatus {
        decode(LangfuseStatus.self, """
        {"configured":\(!empty),"enabled":\(!empty),"destination":"eu",
         "destinations":[{"key":"eu","baseUrl":"https://example.org"}],
         "promptSync":{"available":true,"enabled":\(!empty)}}
        """)
    }

    var libraries: [SharePointItem] {
        let data = Data(#"{"value":[{"id":"work","name":"Project documents and meeting minutes"},{"id":"team","name":"Team"}]}"#.utf8)
        return try! SharePointPage(data: data, parent: nil).items
    }

    func locations(_ directory: SharePointDirectory, site: SharePointSite) -> [SharePointLocation] {
        let path = directory == .files ? "demo-my.sharepoint.com/personal/user_demo_com/Plan.docx"
            : "demo.sharepoint.com/sites/Plan"
        let data = Data("""
        {"PrimaryQueryResult":{"RelevantResults":{"TotalRows":1,"Table":{"Rows":[
          {"Cells":[{"Key":"Title","Value":"Quarterly planning and delivery schedule"},
            {"Key":"Path","Value":"https://\(path)"},
            {"Key":"SiteId","Value":"10000000-1111-2222-3333-444444444444"},
            {"Key":"WebId","Value":"20000000-1111-2222-3333-444444444444"},
            {"Key":"ListId","Value":"30000000-1111-2222-3333-444444444444"},
            {"Key":"ListItemID","Value":"12"}]}
        ]}}}}
        """.utf8)
        return try! SharePointDirectoryPage(data: data, directory: directory, start: 0, tenant: site).locations
    }

    var agents: [AgentReference] {
        empty ? [] : [.init(id: "research", name: "Market research and analysis"),
                      .init(id: "review", name: "Editorial review")]
    }

    var graph: SubagentGraph {
        var graph = SubagentGraph()
        if empty { return graph }
        graph.name = "Research and verification"
        graph.type = "research"
        graph.members = agents.map(\.id)
        graph.entry = "research"
        graph.result = "review"
        var edge = SubagentGraph.Edge()
        edge.from = ["research"]
        edge.to = ["review"]
        graph.edges = [edge]
        return graph
    }

    var orchestration: AgentOrchestration {
        if empty { return .init() }
        return .init(subagents: .init(raw: [
            "enabled": .bool(true), "graphsEnabled": .bool(true), "graphs": .array([graph.payload]),
            "agent_ids": .array(agents.map { .string($0.id) })
        ]), handoffs: [.init(source: "planner", target: "research")])
    }
}

struct ParityPreview: View {
    let audit: ParityAudit
    let model: AppModel
    let repository: LibreChatRepository
    @State private var presented = false
    @State private var presets: ConversationListModel
    @State private var reader: MessageReadAloudModel

    init(audit: ParityAudit, model: AppModel, repository: LibreChatRepository) {
        self.audit = audit
        self.model = model
        self.repository = repository
        _presets = State(initialValue: ConversationListModel(
            repository: repository, presetRepository: repository, isOffline: { false },
            presetsEnabled: { true }, onUnauthorized: {}
        ))
        _reader = State(initialValue: MessageReadAloudModel(
            profileID: UITestFixture.standard.profile.id, accountID: UITestFixture.standard.session.user.id,
            repository: repository, onUnauthorized: {}
        ))
    }

    private let target = ConversationTarget(endpoint: "openAI", model: "fixture-model-2")
    private let chatID = ConversationID(rawValue: "planning")
    private let agentID = AgentID(rawValue: "planner")
    private var profile: ServerProfile { UITestFixture.standard.profile }
    private var account: AccountID { UITestFixture.standard.session.user.id }

    var body: some View {
        if audit.screen == "answers" || audit.screen == "queue" {
            NavigationStack {
                ScrollView {
                    if audit.screen == "answers" {
                        BranchSiblingControl(entry: .init(
                            parent: .root, message: answer, siblings: [answer, alternate], selectedIndex: 0
                        ), select: { _ in })
                        MessageRow(message: answer, isStreaming: false, onCitationSelected: { _ in },
                                   onArtifactSelected: { _ in }, onGeneratedFileSelected: { _ in },
                                   onBranch: audit.loading ? nil : { _ in }, isBranching: audit.loading)
                            .padding(.horizontal)
                    }
                }
                .navigationTitle("Planning")
                .navigationBarTitleDisplayMode(.inline)
                .safeAreaInset(edge: .bottom) {
                    if audit.screen == "queue" {
                        ServerQueueStrip(turns: [audit.turn], cancel: { _ in }).padding()
                    } else {
                        ComparisonStatus(name: "Market research and analysis", keep: .constant(true), remove: {})
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .background(Color(uiColor: .systemBackground))
                    }
                }
            }
        } else {
            Color.clear.onAppear { presented = true }
                .sheet(isPresented: $presented) { screen }
        }
    }

    private var alternate: ChatMessage {
        ChatMessage(id: .init(rawValue: "alternate"), conversationID: chatID,
                    content: [.text("Check the budget.")], author: .assistant(name: "Planner"))
    }

    private var answer: ChatMessage {
        var message = ChatMessage(id: .init(rawValue: "answer"), conversationID: chatID,
                                  content: [.text("Start with the project timeline."), .text("First, confirm the budget.")],
                                  author: .assistant(name: "Planner"))
        message.responseAgents = [0: "Market research and analysis", 1: "Editorial review"]
        return message
    }

    @ViewBuilder private var screen: some View {
        switch audit.screen {
        case "discord", "slack", "discord-agent", "slack-agent":
            let client = ChannelClient(owner: .init(profile: profile.id, account: account, server: profile.baseURL),
                                       repository: repository, accountName: "Alex", onUnauthorized: {})
            NavigationStack {
                switch audit.screen {
                case "discord-agent": DiscordBindings(client: client, agent: "demo")
                case "slack-agent": SlackBindings(client: client, agent: "demo")
                default: ChannelSettings(client: client, service: audit.screen == "discord" ? .discord : .slack)
                }
            }
        case "events", "watches":
            let context = EventContext(profile: profile.id, account: account, role: "USER", create: true)
            if audit.screen == "watches" {
                EventWatches(repository: repository, context: context, conversation: "planning", onUnauthorized: {})
            } else {
                NavigationStack {
                    EventActivityView(repository: repository, context: context, onUnauthorized: {}, openConversation: nil)
                }
            }
        case "event-setup":
            NavigationStack {
                EventSetupView(repository: repository, context: .init(profile: profile.id, account: account, role: "USER"),
                               onUnauthorized: {})
            }
        case "response-review":
            NavigationStack {
                ReviewDetails(id: "resp_demo", parent: ResponseReviewView(
                    owner: .init(profile: profile.id, account: account, server: profile.baseURL),
                    repository: repository, onUnauthorized: {}
                ))
            }
        case "schedules":
            NavigationStack {
                SchedulesView(repository: repository,
                              context: ScheduleContext(profile: profile.id, account: account, role: "USER",
                                                       canManage: audit.state != "reader"), canUseProjects: true,
                              onUnauthorized: {}, openConversation: { _ in })
            }
        case "branch":
            ConversationForkSheet(selection: .init(profileID: profile.id, accountID: account,
                                                   sourceConversationID: chatID, targetMessage: answer),
                                  submit: { _ in throw CancellationError() }, completed: { _ in })
        case "add-version":
            PromptAddVersionView(groupID: audit.prompt.group.id, add: { _ in throw CancellationError() })
        case "grant-agents":
            NavigationStack {
                KeyGrantAgentsView(repository: repository, key: .init(id: "audit", name: "Planning", keyPrefix: "demo"))
            }
        case "versions":
            NavigationStack {
                PromptManagementDetailView(repository: repository, groupID: audit.prompt.group.id, onUnauthorized: {})
            }
        case "version":
            NavigationStack {
                PromptVersionView(version: audit.prompt.versions[1], isProduction: false,
                                  isPromoting: audit.loading, isOutcomeUnknown: audit.failed, promote: {})
            }
        case "grants":
            KeyGrantSheet(repository: repository, key: .init(id: "audit", name: "Planning", keyPrefix: "demo"),
                          agent: audit.grantAgent)
        case "parameters":
            ChatParameterSheet(repository: repository, target: target,
                               conversation: .init(id: chatID, title: "Planning", target: target),
                               onUnauthorized: {}, apply: { _ in })
        case "presets":
            NavigationStack {
                PresetPickerView(model: presets, selectedPresetID: nil, selected: { _ in })
            }
        case "create":
            PresetCreationView(target: .init(id: "planner", label: "Project planning assistant", target: target),
                               loadSettings: {
                                   if audit.loading { try await Task.sleep(for: .seconds(60)) }
                                   if audit.failed { throw URLError(.notConnectedToInternet) }
                                   return audit.empty ? [:] : ["temperature": .number(0.5), "max_tokens": .number(4096)]
                               }, save: { _, _, _ in throw CancellationError() }, saved: { _ in }, refreshAfterUnknown: {})
        case "tools":
            AgentToolsEditorView(appModel: model, agentID: agentID, agentName: "Planner",
                                 repository: repository, onUnauthorized: {})
        case "graph":
            GraphEditor(graph: audit.graph, agents: audit.agents, commit: { _ in nil })
        case "handoffs", "subagents", "graphs":
            AgentAdvancedEditorView(agentID: agentID, repository: repository, onUnauthorized: {}, marketplace: .init(
                tool: audit.screen == "graphs" ? .graphs : (audit.screen == "handoffs" ? .handoffs : .subagents),
                config: .init(subagentsEnabled: true, fileSharingEnabled: true, graphsEnabled: true),
                draft: audit.orchestration, apply: { _ in }
            ))
        default:
            integrations
        }
    }

    @ViewBuilder private var integrations: some View {
        switch audit.screen {
        case "langfuse", "catalog", "revision":
            let context = LangfuseContext(profile: profile.id, account: account,
                                          access: LangfuseAccess(audit.startup)!, baseURL: profile.baseURL)
            NavigationStack {
                if audit.screen == "catalog" {
                    LangfuseCatalog(repository: repository, context: context, onUnauthorized: {})
                } else if audit.screen == "revision" {
                    LangfusePreview(repository: repository, context: context, item: audit.catalog.items[0], onUnauthorized: {})
                } else {
                    LangfuseSettingsView(repository: repository, context: context, onUnauthorized: {})
                }
            }
        case "speech":
            ReadAloudVoiceSheet(model: reader)
        case "dictation":
            VoiceDictationSheet(profileID: profile.id, accountID: account, serverHost: "example.org",
                                repository: repository, onUnauthorized: {}, onTranscript: { _ in })
        default:
            let context = SharePointContext(site: SharePointSite(configuration: audit.startup, provider: "openid")!,
                                            profileID: profile.id, accountID: account, epoch: 0)
            if audit.screen == "sharepoint" {
                SharePointPicker(context: context, repository: repository, receive: { _, _, _ in })
            } else {
                let organization = audit.screen == "organization"
                NavigationStack {
                    SharePointDirectoryView(context: context, repository: repository,
                                            directory: organization ? .organization : .libraries,
                                            sharedScope: audit.screen == "onedrive" ? .files : .libraries)
                        .navigationTitle(organization ? "Organization" : "Shared")
                        .navigationBarTitleDisplayMode(.inline)
                }
            }
        }
    }
}
#endif
