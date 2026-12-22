import Foundation
import LibreChatDomain
import Testing
@testable import LibreChatProtocol

struct ScheduleAuthorizationTests {
    private func offer() throws -> ScheduleGrant {
        try JSONDecoder().decode(ScheduleGrant.self, from: Data(#"""
        {"state":"active","revision":"r1","offer":{"digest":"offer","workspaceDigest":"roots","maxLifetimeHours":8},
         "tools":{"offered":["execute_code"],"allowed":[]},"targets":[],"changed":{},"asking":{},"allowed":{},
         "everything":false,"approval":true}
        """#.utf8))
    }

    @Test func individualApprovalOverridesAllTools() {
        let all = KeyGrantDraft.allTools
        let allowed: Set<String> = [all, "read", "write"]
        let selected = ScheduleAuthorization.approvals(["read"], allowed: allowed, tool: all, enabled: true)
        #expect(selected == allowed)
        let reduced = ScheduleAuthorization.approvals(selected, allowed: allowed, tool: "read", enabled: false)
        #expect(reduced == ["write"])
        #expect(ScheduleAuthorization.approvals(selected, allowed: allowed, tool: all, enabled: false).isEmpty)
    }

    @Test func workspaceAuthorizationMatchesScope() throws {
        let limits = try JSONDecoder().decode(ScheduleLimitsDTO.self, from: Data(#"{"mcpConsent":true,"codeWorkspaces":true}"#.utf8))
        var draft = ScheduleDraft(nil, limits: limits)
        draft.name = "Review"
        draft.agent = "agent"
        draft.prompt = "Check changes"
        draft.workspaces = [.init(environmentId: "machine", workspaceId: "repo")]
        #expect(draft.problem(original: nil, limits: limits) != nil)
        let grant = try offer()
        let choice = try ScheduleAuthorization(grant: grant, original: nil, draft: draft,
            hours: 2, tools: ["execute_code"], allow: [:], ask: [:], everything: false)
        draft.authorization = choice
        let request = try draft.request(original: nil, limits: limits, requestID: UUID())
        let body = try #require(request.body)
        let json = try JSONDecoder().decode(JSONValue.self, from: body)
        #expect(json["authorization"]?["workspaceDigest"] == .string("roots"))
        #expect(json["authorization"]?["expectedRevision"] == nil)
        #expect(json["codeWorkspaces"]?.arrayValue?.first?["workspaceId"] == .string("repo"))
        draft.workspaces = nil
        #expect(draft.problem(original: nil, limits: limits) != nil)
        #expect(throws: LibreChatProtocolError.invalidResponse) {
            try ScheduleAuthorization(grant: grant, original: nil, draft: draft, hours: 2,
                                      tools: ["other"], allow: [:], ask: [:], everything: false)
        }
    }

    @Test func confirmAndRevokeUseExistingRevision() throws {
        let schedule = try JSONDecoder().decode(ScheduleDTO.self, from: Data(#"""
        {"id":"job","name":"Review","agent_id":"agent","prompt":"Check","timezone":"UTC","target":"new",
         "cadence":{"frequency":"daily","hour":9,"minute":0},"enabled":true,"runCount":0,"failureCount":0}
        """#.utf8))
        let grant = try offer()
        let draft = ScheduleDraft(schedule, limits: nil)
        let choice = try ScheduleAuthorization(grant: grant, original: schedule, draft: draft,
            hours: 1, tools: ["execute_code"], allow: [:], ask: [:], everything: false)
        let confirm = try choice.confirm()
        #expect(confirm.pathComponents == ["api", "schedules", "job", "mcp-consent"])
        let body = try #require(confirm.body)
        let json = try JSONDecoder().decode(JSONValue.self, from: body)
        #expect(json["expectedRevision"] == .string("r1"))
        let revoke = try ScheduleAuthorization.revoke("job", revision: "r1")
        #expect(revoke.method == .delete)
        #expect(revoke.retryPolicy == .never)
    }
}
