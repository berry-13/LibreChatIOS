import Foundation
import Testing
@testable import LibreChatProtocol

struct AgentEventsTests {
    @Test func sharingUsesTheResourceAndLimitsEveryoneToManagers() throws {
        let data = Data(#"{"permissions":1,"resourceId":"db"}"#.utf8)
        let grant = try JSONDecoder().decode(EventSetup.Connection.Grant.self, from: data)
        #expect(grant.sharingID(manager: false) == nil)
        #expect(grant.sharingID(manager: true) == "db")
        let role: JSONValue = .object(["permissions": .object(["PEOPLE_PICKER": .object(["VIEW_USERS": .bool(true)])])])
        let scopes = ShareScopes(role: role, resourceType: .eventConnection)
        #expect(scopes.principalTypes == ["user"])
        #expect(!scopes.everyone)
        #expect(ShareScopes(role: role, resourceType: .eventConnection, eventManager: true).everyone)
        #expect(!ShareScopes(role: role, resourceType: .agent).canShare)
    }

    @Test func multipleEventsExposeOnlyApplicableFields() {
        let check = ["github.check_suite.completed"]
        #expect(!EventRule.fields(check).contains("body"))
        let fields = EventRule.fields(check + ["github.pull_request_review.submitted"])
        #expect(fields.contains("review.state"))
        #expect(fields.contains("check.conclusion"))
        #expect(fields.contains("body"))
        #expect(!fields.contains("team"))
        #expect(fields.count == Set(fields).count)
    }

    @Test func untouchedRulesRetainEmbeddedNewlinesAndSpaces() throws {
        let data = Data(#"""
        {"match":"any","rules":[{"field":"body","op":"contains","value":" ready "},
        {"field":"team","op":"in","value":["Product\nDesign","Engineering"]}]}
        """#.utf8)
        let decoder = JSONDecoder()
        let conditions = try decoder.decode(EventConditions.self, from: data)
        let raw = try decoder.decode(JSONValue.self, from: data)
        #expect(JSONValue.array(conditions.rules.compactMap(\.encoded)) == raw["rules"])
        var changed = conditions.rules[0]
        changed.text = "done"
        #expect(changed.encoded?["value"] == .string("done"))
    }

    @Test func filterAndRuleBoundaries() throws {
        #expect(EventRule.valid(["invoice.*", "billing:paid"], key: "types"))
        #expect(!EventRule.valid(["*"], key: "types"))
        #expect(!EventRule.valid(["a*b"], key: "types"))
        #expect(!EventRule.valid(Array(repeating: "a", count: 51), key: "labels"))
        let data = Data(#"{"field":"team","op":"in","value":["Product, Design","Engineering"]}"#.utf8)
        let decoder = JSONDecoder()
        let rule = try decoder.decode(EventRule.self, from: data)
        let original = try decoder.decode(JSONValue.self, from: data)
        #expect(rule.encoded == original)
        var size = EventRule(field: "bytes")
        size.op = "gt"
        size.text = "NaN"
        #expect(size.encoded == nil)
        size.text = "42"
        #expect(size.encoded?["value"] == .number(42))
        size.op = "missing"
        #expect(size.encoded?["value"] == nil)
    }

    @Test func subscriptionAuthorizationIncludesRevisionAndRejectsRemovedTools() throws {
        let data = Data(#"""
        {"state":"missing","targets":[],"changed":{},"asking":{},"allowed":{},"approval":false,"everything":false,
         "offer":{"digest":"demo","maxLifetimeHours":2},"tools":{"offered":["search"],"allowed":[]}}
        """#.utf8)
        let grant = try JSONDecoder().decode(ScheduleGrant.self, from: data)
        let fields = try ScheduleAuthorization.fields(grant: grant, hours: 2, tools: ["search"],
                                                      allow: [:], ask: [:], everything: false)
        #expect(fields["expectedRevision"] == .null)
        #expect(fields["tools"] == .array([.string("search")]))
        #expect(throws: LibreChatProtocolError.self) {
            try ScheduleAuthorization.fields(grant: grant, hours: 1, tools: ["removed"],
                                             allow: [:], ask: [:], everything: false)
        }
    }
    @Test func eventAccessIsIndependentOfSchedules() throws {
        let decoder = JSONDecoder()
        let role = try decoder.decode(LibreChatRoleDTO.self, from: Data(#"{"permissions":{"AGENT_EVENTS":{"USE":true,"CREATE":true}}}"#.utf8))
        let config = try decoder.decode(StartupConfigDTO.self, from: Data(#"{"agentEventsEnabled":true}"#.utf8))
        #expect(AgentEventsAPI.available(config: config, role: role))
        #expect(role.permissions?.agentEvents?.create == true)
        #expect(!AgentEventsAPI.available(config: config, role: LibreChatRoleDTO()))
        var blocked = config
        blocked.automationsUnavailable = "clustered"
        #expect(!AgentEventsAPI.available(config: blocked, role: role))
    }

    @Test func activityRetainsOpaqueCursorAndChat() throws {
        let data = Data(#"""
        {"activity":[{"id":"a","type":"issue","receivedAt":"2026-12-01T10:00:00Z","outcome":"queued",
         "run":{"status":"completed","conversationId":"c"}}],"next":"a+b/c="}
        """#.utf8)
        let page = try JSONDecoder().decode(AgentEventPage.self, from: data)
        #expect(page.activity.first?.run?.conversationId == "c")
        #expect(AgentEventsAPI.activity(before: page.next).queryItems.first?.value == "a+b/c=")
    }
}
