#if DEBUG
import Foundation

/// Sample data for the preview tour (`-ui-test-fixtures -ui-preview`): an
/// administrator on a deployment with Insights, traces, code environments,
/// pull requests and the context meter turned on. Everything is local; no
/// request leaves the simulator.
enum UITestFixturePreview {
    static let isEnabled = ProcessInfo.processInfo.arguments.contains("-ui-preview")

    /// A preview answer for the request, or nil to use the standard fixture.
    static func payload(for request: URLRequest) -> (status: Int, body: Any)? {
        let path = request.url?.path ?? ""
        let conversation = "fixture-conversation"
        if request.httpMethod == "POST", path == "/api/convos/pull-requests" {
            return (200, ["results": [["conversationId": conversation, "pullRequest": pullRequest]]])
        }
        switch path {
        case "/api/auth/refresh":
            return (200, ["token": "ui-test-token", "user": ["_id": "ui-test-account", "name": "UI Test User", "role": "ADMIN"]])
        case "/api/config":
            return (200, [
                "appTitle": "LibreChat Preview",
                "emailLoginEnabled": true,
                "insightsEnabled": true,
                "pullRequestsEnabled": true,
                "pullRequestsBatchVersion": 1,
                "endpoints": endpoints,
                "interface": [
                    "modelSelect": true,
                    "presets": true,
                    "temporaryChat": true,
                    "contextCost": true,
                    "traceViewer": ["enabled": true, "showInputOutput": true, "showToolNames": true]
                ]
            ])
        case "/api/endpoints":
            return (200, endpoints)
        case "/api/endpoints/token-config":
            return (200, ["openAI": ["fixture-model": ["context": 128_000, "prompt": 2.5, "completion": 10]]])
        case "/api/roles/ADMIN", "/api/roles/USER":
            let name = path.hasSuffix("ADMIN") ? "ADMIN" : "USER"
            return (200, ["name": name, "permissions": [
                "TEMPORARY_CHAT": ["USE": true],
                "AGENTS": ["USE": true, "CREATE": true, "SHARE": true, "SHARE_PUBLIC": false],
                "PROMPTS": ["USE": true, "CREATE": true, "SHARE": true, "SHARE_PUBLIC": true],
                "MEMORIES": ["USE": true, "CREATE": true, "UPDATE": true, "READ": true, "OPT_OUT": true],
                "PEOPLE_PICKER": ["VIEW_USERS": true, "VIEW_GROUPS": false, "VIEW_ROLES": false]
            ]])
        case "/api/admin/roles":
            return (200, ["roles": [["name": "ADMIN"], ["name": "USER"], ["name": "reviewers"]]])
        case "/api/convos":
            return (200, [codeConversation])
        case "/api/convos/\(conversation)":
            return (200, codeConversation)
        case "/api/convos/\(conversation)/pull-request":
            return (200, ["pullRequest": pullRequest])
        case "/api/pull-requests/oauth/status":
            return (200, ["configured": true, "provider": "github", "connected": true, "login": "preview-user"])
        case "/api/insights/access":
            return (200, ["access": true, "scopes": ["all", "agents"]])
        case "/api/insights":
            return (200, insights)
        case "/api/insights/conversations":
            return (200, ["conversations": [[
                "conversationId": conversation, "title": "Fixture conversation", "agentId": "agent_fixture_existing",
                "agentName": "Fixture analyst", "endpoint": "agents", "model": "fixture-model", "date": "2026-12-14",
                "userId": "u1", "name": "Ada", "email": "ada@example.invalid",
                "firstMessage": "Summarize last week's incidents", "messages": 12, "totalTokens": 18_400
            ]], "page": 1, "pageSize": 20, "pages": 1, "total": 1])
        case "/api/traces/\(conversation)/availability":
            return (200, ["available": true])
        case "/api/traces/\(conversation)/records":
            return (200, ["records": traceRecords, "nextCursor": NSNull(), "sourceId": "preview"])
        case "/api/code-environments":
            return (200, ["environments": [[
                "id": "env-preview", "resourceId": "res-preview", "name": "Build machine", "type": "attached",
                "canEdit": true, "canDelete": true,
                "configSchema": ["permissions": [
                    "fileWrite": ["allowed": ["allow", "ask", "deny"], "default": "ask"],
                    "commandExecution": ["allowed": ["allow", "ask", "deny"], "default": "ask"]
                ]],
                "settings": ["permissions": ["fileWrite": "allow", "commandExecution": "ask"]]
            ]], "controlPlanes": [["id": "cp-main", "name": "Main"]]])
        case "/api/code-environments/env-preview/status":
            return (200, ["environmentId": "env-preview", "status": "ready", "sandboxProfile": "standard", "runtimes": ["node", "python"]])
        default:
            return nil
        }
    }

    /// Token counts on the fixture history, so the context meter has usage to show.
    static func tokenCount(forMessage index: Int) -> Int? {
        isEnabled ? 180 + (index % 7) * 45 : nil
    }

    private static var endpoints: [String: Any] {
        [
            "openAI": ["type": "openAI", "name": "OpenAI"],
            "agents": ["type": "agents", "name": "Agents", "disableBuilder": false,
                       "capabilities": ["execute_code", "stateful_code_sessions", "tools"]]
        ]
    }

    private static var codeConversation: [String: Any] {
        [
            "conversationId": "fixture-conversation",
            "title": "Fixture conversation",
            "endpoint": "openAI",
            "endpointType": "openAI",
            "model": "fixture-model",
            "updatedAt": "2026-12-14T09:00:00Z",
            "isArchived": false,
            "codeEnvironmentMode": "attached",
            "codeDecisionListed": true
        ]
    }

    private static var pullRequest: [String: Any] {
        [
            "number": 128, "title": "Add retry budget to the sync worker",
            "url": "https://example.invalid/acme/app/pull/128", "provider": "github",
            "additions": 214, "deletions": 37, "state": "open", "isDraft": false,
            "mergeable": "clean", "checks": "running"
        ]
    }

    private static var insights: [String: Any] {
        let days = (8...14).map { "2026-12-\(String(format: "%02d", $0))" }
        let timeline = days.enumerated().map { offset, day in
            ["date": day, "conversations": 6 + offset * 2, "users": 3 + offset, "messages": 40 + offset * 11, "totalTokens": 52_000 + offset * 9_000]
        }
        return [
            "scope": "all",
            "agents": [["id": "agent_fixture_existing", "name": "Fixture analyst"]],
            "range": ["from": "2026-12-08", "to": "2026-12-14", "bucket": "day"],
            "summary": ["totalUsers": 18, "totalConversations": 104, "totalMessages": 731, "totalTokens": 912_400, "totalCost": 14.82, "newUsers": 4],
            "previous": ["totalUsers": 15, "totalConversations": 88, "totalMessages": 610, "totalTokens": 801_000, "totalCost": 12.4, "newUsers": 2],
            "timeline": timeline,
            "previousTimeline": [],
            "models": [
                ["model": "fixture-model", "messages": 512, "promptTokens": 520_000, "completionTokens": 180_000, "totalTokens": 700_000, "cost": 10.9],
                ["model": "fixture-model-2", "messages": 219, "promptTokens": 150_000, "completionTokens": 62_400, "totalTokens": 212_400, "cost": 3.92]
            ],
            "endpoints": [["endpoint": "agents", "conversations": 71], ["endpoint": "openAI", "conversations": 33]],
            "topAgents": [["id": "agent_fixture_existing", "name": "Fixture analyst", "conversations": 71, "users": 12]],
            "heatmap": (0..<7).map { day in (0..<24).map { hour in (hour >= 8 && hour <= 18) ? (day + hour) % 6 : 0 } },
            "quality": ["responses": 365, "errors": 4, "positive": 41, "negative": 3],
            "topUsers": [
                ["userId": "u1", "name": "Ada", "email": "ada@example.invalid", "conversations": 22, "messages": 160],
                ["userId": "u2", "name": "Grace", "email": "grace@example.invalid", "conversations": 17, "messages": 121]
            ],
            "churnedUsers": []
        ]
    }

    private static var traceRecords: [[String: Any]] {
        let message = "fixture-message-80"
        return [
            ["id": "r-gen", "traceId": "t1", "messageId": message, "parentId": NSNull(), "kind": "generation", "role": "model",
             "name": "Fixture analyst", "model": "fixture-model", "startTime": "2026-12-14T09:00:00.000Z",
             "endTime": "2026-12-14T09:00:06.400Z", "completionStartTime": "2026-12-14T09:00:00.900Z", "status": "ok",
             "usage": ["input": 4_210, "output": 612], "cost": 0.0167],
            ["id": "r-tool", "traceId": "t1", "messageId": message, "parentId": "r-gen", "kind": "tool", "role": "tools",
             "name": "search_incidents", "startTime": "2026-12-14T09:00:01.200Z", "endTime": "2026-12-14T09:00:02.100Z",
             "status": "ok", "tools": ["search_incidents"]],
            ["id": "r-gen2", "traceId": "t1", "messageId": message, "parentId": "r-gen", "kind": "generation", "role": "model",
             "name": "Fixture analyst", "model": "fixture-model", "startTime": "2026-12-14T09:00:02.300Z",
             "endTime": "2026-12-14T09:00:06.300Z", "status": "ok", "usage": ["input": 3_900, "output": 540], "cost": 0.0151]
        ]
    }
}
#endif
