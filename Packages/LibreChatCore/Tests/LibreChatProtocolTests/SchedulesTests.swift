import Foundation
import Testing
@testable import LibreChatProtocol

struct SchedulesTests {
    private func list(_ fields: String) throws -> ScheduleDTO {
        let json = """
        {"schedules":[{"id":"job/1","name":"Briefing","agent_id":"planner","prompt":"Summary",
        "target":"new","timezone":"UTC","cadence":{"frequency":"cron","expression":"0 9 * * 1-5"},
        "runCount":4,"failureCount":0,\(fields)}]}
        """
        let data = try JSONDecoder().decode(ScheduleListDTO.self, from: Data(json.utf8))
        return try #require(data.schedules.first)
    }

    @Test func changingAndRemovingRoots() throws {
        let limits = try JSONDecoder().decode(ScheduleLimitsDTO.self, from: Data(#"{"codeWorkspaces":true}"#.utf8))
        let item = try list(#""enabled":false,"codeWorkspaces":[{"environmentId":"m","workspaceId":"w","checkout":"isolated","additionalWorkspaceIds":["x"]}]"#)
        var draft = ScheduleDraft(item, limits: limits)
        draft.selectWorkspace(environment: "m", root: "w", owners: [])
        #expect(draft.workspaces == item.codeWorkspaces)
        draft.selectWorkspace(environment: "m", root: "y", owners: [])
        #expect(draft.workspaces?.first?.agentIds == nil)
        #expect(draft.problem(original: item, limits: limits) != nil)
        draft.agent = "another"
        draft.workspaces = nil
        let request = try draft.request(original: item, limits: limits, requestID: UUID())
        let body = try JSONDecoder().decode(JSONValue.self, from: #require(request.body))
        #expect(body["codeWorkspaces"] == .null)
    }

    @Test func availabilityAndRole() throws {
        for setting: JSONValue? in [nil, .null, .bool(false), .string("true"), .object(["use": .bool(false)])] {
            #expect(!LibreChatSchedulesAPI.available(setting))
        }
        #expect(LibreChatSchedulesAPI.available(.bool(true)))
        #expect(LibreChatSchedulesAPI.available(.object([:])))
        let blocked = Data(#"{"automationsUnavailable":"clustered","interface":{"schedules":true}}"#.utf8)
        let config = try JSONDecoder().decode(StartupConfigDTO.self, from: blocked)
        #expect(!LibreChatSchedulesAPI.available(config: config))
        let data = Data(#"{"permissions":{"SCHEDULES":{"USE":true,"CREATE":false}}}"#.utf8)
        let role = try JSONDecoder().decode(LibreChatRoleDTO.self, from: data)
        #expect(role.permissions?.schedules?.use == true)
        #expect(role.permissions?.schedules?.create == false)
    }

    @Test func mutationContracts() throws {
        let item = try list(#""enabled":true,"configRevision":2"#)
        #expect(item.cadence.expression == "0 9 * * 1-5")
        let patch = try LibreChatSchedulesAPI.setEnabled(false, for: item)
        #expect(patch.method == .patch)
        #expect(patch.retryPolicy == .never)
        #expect(patch.pathComponents == ["api", "schedules", "job/1"])
        let body = try #require(patch.body)
        let json = try JSONDecoder().decode(JSONValue.self, from: body)
        #expect(json == .object(["enabled": .bool(false), "expectedConfigRevision": .number(2)]))
        let run = try LibreChatSchedulesAPI.run(item)
        #expect(run.method == .post)
        #expect(run.retryPolicy == .never)
        #expect(run.pathComponents == ["api", "schedules", "job/1", "run"])
        let reply = Data(#"{"scheduleId":"job/1","status":"started","conversationId":"chat"}"#.utf8)
        let started = try JSONDecoder().decode(ScheduleStartedDTO.self, from: reply)
        #expect(started.conversationId == "chat")
    }

    @Test func legacyToggleAndUnavailableRuns() throws {
        let item = try list(#""enabled":false,"codeWorkspaces":[]"#)
        let patch = try LibreChatSchedulesAPI.setEnabled(true, for: item)
        let body = try #require(patch.body)
        let json = try JSONDecoder().decode(JSONValue.self, from: body)
        #expect(json == .object(["enabled": .bool(true)]))
        #expect(throws: LibreChatProtocolError.invalidResponse) {
            try LibreChatSchedulesAPI.run(item)
        }
        let busy = try list(#""enabled":true,"inFlight":[{"conversationId":"live"}]"#)
        #expect(!busy.canRun)
    }

    @Test func overlappingActivityPages() throws {
        let cursor = "a/b+c="
        let query = LibreChatSchedulesAPI.activity(before: cursor).queryItems
        #expect(query == [URLQueryItem(name: "before", value: cursor)])
        let first = Data(#"{"runs":[{"id":"1","scheduleId":"x","scheduledFor":"now","status":"started"}],"next":"a/b+c="}"#.utf8)
        let second = Data(#"""
        {"runs":[{"id":"1","scheduleId":"x","scheduledFor":"now","status":"success","conversationId":"ready"},
                 {"id":"2","scheduleId":"x","scheduledFor":"earlier","status":"future_code"}],"next":"a/b+c="}
        """#.utf8)
        let page = try JSONDecoder().decode(ScheduleActivityDTO.self, from: first)
        let more = try JSONDecoder().decode(ScheduleActivityDTO.self, from: second)
        let merged = page.appending(more)
        #expect(merged.runs.map(\.id) == ["1", "2"])
        #expect(merged.runs.first?.conversationId == "ready")
        #expect(merged.next == nil)
    }
}

extension SchedulesTests {
    @Test func createRequestKeepsIdentityAndSortedWeekdays() throws {
        var draft = ScheduleDraft(nil, limits: nil)
        draft.name = " Morning "
        draft.agent = "agent"
        draft.prompt = "Brief me on {{date}}"
        draft.frequency = "weekly"
        draft.days = [6, 1]
        draft.project = "launch"
        draft.zone = "Europe/Rome"
        let key = UUID()
        let create = try draft.request(original: nil, limits: nil, requestID: key)
        #expect(create.method == .post)
        #expect(create.retryPolicy == .never)
        let body = try #require(create.body)
        let value = try JSONDecoder().decode(JSONValue.self, from: body)
        #expect(value["name"] == .string("Morning"))
        #expect(value["chatProjectId"] == .string("launch"))
        #expect(value["clientRequestId"] == .string(key.uuidString))
        #expect(value["cadence"]?["daysOfWeek"] == .array([.number(1), .number(6)]))
        #expect(value["target"] == .string("new"))
    }

    @Test func editPreservesUnrelatedFieldsAndDeleteHasNoRetry() throws {
        let job = try list(#""enabled":true,"configRevision":9,"chatProjectId":"project""#)
        var draft = ScheduleDraft(job, limits: nil)
        draft.project = ""
        draft.prompt = "Changed"
        let patch = try draft.request(original: job, limits: nil, requestID: UUID())
        let body = try #require(patch.body)
        let json = try JSONDecoder().decode(JSONValue.self, from: body)
        #expect(json == .object(["prompt": .string("Changed"), "chatProjectId": .null,
                                 "expectedConfigRevision": .number(9)]))
        let delete = LibreChatSchedulesAPI.delete(job)
        #expect(delete.method == .delete)
        #expect(delete.pathComponents == ["api", "schedules", "job/1"])
        #expect(delete.retryPolicy == .never)
        let reply = try JSONDecoder().decode(ScheduleDeletionDTO.self, from: Data(#"{"id":"job/1"}"#.utf8))
        #expect(reply.id == job.id)
    }

    @Test func draftLimitsAndRequiredProject() throws {
        let limits = try JSONDecoder().decode(ScheduleLimitsDTO.self, from:
            Data(#"{"requireProject":true,"minIntervalMinutes":90}"#.utf8))
        var draft = ScheduleDraft(nil, limits: limits)
        draft.name = String(repeating: "🌊", count: 128)
        draft.prompt = "Summary"
        draft.agent = "agent"
        #expect(draft.problem(original: nil, limits: limits) != nil)
        draft.project = "launch"
        #expect(draft.problem(original: nil, limits: limits) == nil)
        draft.name += "A"
        #expect(draft.problem(original: nil, limits: limits) != nil)
        draft.name = "Briefing"
        draft.frequency = "weekly"
        draft.days = []
        #expect(draft.problem(original: nil, limits: limits) != nil)
        draft.frequency = "hourly"
        #expect(draft.problem(original: nil, limits: limits) != nil)
    }
}

extension SchedulesTests {
    @Test func fixedDestinationAndFiles() throws {
        let limits = try JSONDecoder().decode(ScheduleLimitsDTO.self, from: Data(#"{"fixed":true}"#.utf8))
        var draft = ScheduleDraft(nil, limits: limits)
        draft.agent = "planner"
        draft.prompt = "Brief me"
        draft.name = "Morning"
        draft.chat = UUID().uuidString
        draft.files = ["brief"]
        #expect(draft.problem(original: nil, limits: nil) != nil)
        let request = try draft.request(original: nil, limits: limits, requestID: UUID())
        let body = try #require(request.body)
        let json = try JSONDecoder().decode(JSONValue.self, from: body)
        #expect(json["target"] == .string("fixed"))
        #expect(json["targetConversationId"] == .string(draft.chat))
        #expect(json["file_ids"] == .array([.string("brief")]))
        draft.project = "project"
        #expect(draft.chat.isEmpty)
        draft.files = (0...10).map(String.init)
        #expect(draft.problem(original: nil, limits: limits) != nil)
        let item = try list(#""enabled":true,"file_ids":["brief"]"#)
        var edit = ScheduleDraft(item, limits: limits)
        edit.files = []
        let patch = try edit.request(original: item, limits: limits, requestID: UUID())
        let data = try #require(patch.body)
        let diff = try JSONDecoder().decode(JSONValue.self, from: data)
        #expect(diff == .object(["file_ids": .array([])]))
    }

    @Test func onlyRetainedAgentChatsMatch() throws {
        let page = try JSONDecoder().decode(ScheduleChatPage.self, from: Data(#"""
        {"conversations":[
          {"conversationId":"11111111-2222-4333-8444-555555555555","endpoint":"agents","agent_id":"a"},
          {"conversationId":"11111111-2222-4333-8444-555555555556","endpoint":"agents","agent_id":"a","retentionDeadline":"tomorrow"}
        ]}
        """#.utf8))
        #expect(page.choices(agent: "a", project: "").count == 1)
        #expect(page.choices(agent: "b", project: "").isEmpty)
        #expect(page.choices(agent: "a", project: "other").isEmpty)
    }
}
