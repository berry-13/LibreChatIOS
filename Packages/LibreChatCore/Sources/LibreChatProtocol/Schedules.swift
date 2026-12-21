import Foundation
import LibreChatDomain

public struct SchedulePermissionsDTO: Decodable, Equatable, Sendable {
    public let use: Bool?
    public let create: Bool?

    private enum CodingKeys: String, CodingKey {
        case use = "USE"
        case create = "CREATE"
    }
}

public struct ScheduleListDTO: Decodable, Sendable {
    public let schedules: [ScheduleDTO]
    public let limits: ScheduleLimitsDTO?
}

public struct ScheduleDTO: Decodable, Identifiable, Sendable {
    public struct Cadence: Decodable, Sendable {
        public let frequency: String
        public let expression: String?
        public let hour: Int?
        public let minute: Int?
        public let daysOfWeek: [Int]?
    }

    public struct LastRun: Decodable, Sendable {
        public let conversationId: String?
        public let status: String
        public let firedAt: String
    }

    public struct ActiveRun: Decodable, Sendable {
        public let conversationId: String
    }

    public let id: String
    public let name: String
    public let prompt: String
    public let agent_id: String
    public let file_ids: [String]?
    public let timezone: String
    public let cadence: Cadence
    public let enabled: Bool
    public let target: String
    public let targetConversationId: String?
    public let chatProjectId: String?
    public let nextRunAt: String?
    public let disabledReason: String?
    public let lastRun: LastRun?
    public let inFlight: [ActiveRun]?
    public let runCount: Int
    public let failureCount: Int
    public let configRevision: Int?
    public let codeWorkspaces: [CodeWorkspaceSelection]?
    public let hasMCPConsent: Bool?
    public let mcpStrict: Bool?

    public var canRun: Bool {
        (enabled || codeWorkspaces == nil) && (inFlight ?? []).isEmpty
    }
}

public struct ScheduleRunDTO: Decodable, Identifiable, Sendable {
    public let id: String
    public let scheduleId: String
    public let scheduledFor: String
    public let firedAt: String?
    public let status: String
    public let conversationId: String?
    public let durationMs: Int?
}

public struct ScheduleActivityDTO: Decodable, Sendable {
    public let runs: [ScheduleRunDTO]
    public let next: String?

    /// Preserve the server's occurrence order while refreshing any overlapping row.
    public func appending(_ page: Self) -> Self {
        var index = [String: Int]()
        var merged = [ScheduleRunDTO]()
        for run in runs + page.runs {
            if let position = index[run.id] {
                merged[position] = run
            } else {
                index[run.id] = merged.count
                merged.append(run)
            }
        }
        return Self(runs: merged, next: page.next == next ? nil : page.next)
    }
}

public struct ScheduleStartedDTO: Decodable, Sendable {
    public let scheduleId: String
    public let conversationId: String?
    public let status: String
}

public enum LibreChatSchedulesAPI {
    public static func available(config: StartupConfigDTO?) -> Bool {
        config?.automationsUnavailable != "clustered" && available(config?.interface?["schedules"])
    }

    static func available(_ setting: JSONValue?) -> Bool {
        switch setting {
        case .bool(true): true
        case let .object(options): options["use"] == nil || options["use"] == .bool(true)
        default: false
        }
    }

    public static func list() -> APIRequest<ScheduleListDTO> {
        APIRequest(path: "api/schedules")
    }

    public static func activity(before: String? = nil) -> APIRequest<ScheduleActivityDTO> {
        APIRequest(path: "api/schedules/runs", queryItems: before.map {
            [URLQueryItem(name: "before", value: $0)]
        } ?? [])
    }

    public static func setEnabled(_ enabled: Bool, for schedule: ScheduleDTO) throws -> APIRequest<ScheduleDTO> {
        if let revision = schedule.configRevision, revision < 0 {
            throw LibreChatProtocolError.invalidResponse
        }
        struct Change: Encodable, Sendable {
            let enabled: Bool
            let expectedConfigRevision: Int?
        }
        return try APIRequest(method: .patch, path: "api/schedules/\(schedule.id)",
                              pathComponents: ["api", "schedules", schedule.id],
                              body: Change(enabled: enabled, expectedConfigRevision: schedule.configRevision),
                              retryPolicy: .never)
    }

    public static func run(_ schedule: ScheduleDTO) throws -> APIRequest<ScheduleStartedDTO> {
        guard schedule.canRun else { throw LibreChatProtocolError.invalidResponse }
        return APIRequest(method: .post, path: "api/schedules/\(schedule.id)/run",
                          pathComponents: ["api", "schedules", schedule.id, "run"], retryPolicy: .never)
    }
}
