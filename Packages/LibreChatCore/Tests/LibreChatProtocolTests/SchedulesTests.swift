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
