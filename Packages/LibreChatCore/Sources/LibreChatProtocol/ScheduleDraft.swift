import Foundation
import LibreChatDomain

public struct ScheduleLimitsDTO: Decodable, Sendable {
    public let fixed: Bool?
    public let maxPerUser: Int?
    public let projectId: String?
    public let requireProject: Bool?
    public let minIntervalMinutes: Int?
    public let placeholders: Bool?
    public let mcpConsent: Bool?
    public let codeWorkspaces: Bool?
}

public struct ScheduleDeletionDTO: Decodable, Sendable {
    public let id: String
}

public struct ScheduleDraft: Equatable, Sendable {
    public var workspaces: [CodeWorkspaceSelection]?
    public var authorization: ScheduleAuthorization?
    public var name: String
    public var prompt: String
    public var agent: String { didSet { if agent != oldValue { chat = "" } } }
    public var project: String { didSet { if project != oldValue { chat = "" } } }
    public var chat = ""
    public var files: [String]
    public var frequency: String
    public var hour: Int
    public var minute: Int
    public var days: Set<Int>
    public var cron: String
    public var zone: String
    public var enabled: Bool
    public var strict: Bool

    public init(_ schedule: ScheduleDTO?, limits: ScheduleLimitsDTO?) {
        workspaces = schedule?.codeWorkspaces
        files = schedule?.file_ids ?? []
        name = schedule?.name ?? ""
        prompt = schedule?.prompt ?? ""
        agent = schedule?.agent_id ?? ""
        project = limits?.projectId ?? schedule?.chatProjectId ?? ""
        frequency = schedule?.cadence.frequency ?? "daily"
        hour = schedule?.cadence.hour ?? 9
        minute = schedule?.cadence.minute ?? 0
        days = Set(schedule?.cadence.daysOfWeek ?? [1])
        cron = schedule?.cadence.expression ?? ""
        zone = schedule?.timezone ?? TimeZone.current.identifier
        enabled = schedule?.enabled ?? true
        strict = schedule?.mcpStrict ?? false
    }

    public mutating func selectWorkspace(environment: String, root: String, owners: [String]?) {
        var choices = workspaces ?? []
        let previous = choices.first { $0.environmentId == environment }
        guard previous?.workspaceId != root else { return }
        choices.removeAll { $0.environmentId == environment }
        let agents = previous?.agentIds ?? owners
        choices.append(.init(environmentId: environment, workspaceId: root,
                             agentIds: agents?.isEmpty == false ? agents : nil))
        workspaces = choices
        authorization = nil
    }

    private func trimmed(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public func problem(original: ScheduleDTO?, limits: ScheduleLimitsDTO?) -> String? {
        if !(1...256).contains(trimmed(name).utf16.count) { return "Enter a name up to 256 characters." }
        let changedRoots = workspaces != original?.codeWorkspaces
        if changedRoots && limits?.codeWorkspaces != true { return "Workspace changes are unavailable." }
        if let authorization {
            guard limits?.mcpConsent == true, authorization.agent == agent,
                  authorization.workspaces == workspaces, authorization.originalID == original?.id else {
                return "Review tool access for this agent and workspace."
            }
        } else if workspaces != nil && changedRoots {
            return "Confirm access for this workspace change."
        }
        if !chat.isEmpty && (original != nil || limits?.fixed != true || UUID(uuidString: chat) == nil) {
            return "Choose an eligible chat."
        }
        if files.count > 10 || Set(files).count != files.count || files.contains("") {
            return "Choose up to ten different files."
        }
        if agent.isEmpty { return "Choose an agent." }
        if !(1...32000).contains(trimmed(prompt).utf16.count) { return "Enter a prompt up to 32,000 characters." }
        if project.isEmpty && limits?.requireProject == true && (original == nil || enabled) {
            return "Choose a project for results."
        }
        guard TimeZone(identifier: zone) != nil else { return "Choose a time zone." }
        if frequency == "cron" {
            return (1...256).contains(trimmed(cron).utf16.count) ? nil : "Enter a cron expression up to 256 characters."
        }
        guard ["hourly", "daily", "weekdays", "weekly"].contains(frequency),
              (0...23).contains(hour), (0...59).contains(minute) else { return "Choose a valid time." }
        if frequency == "weekly" && (days.isEmpty || !days.isSubset(of: Set(0...6))) {
            return "Choose at least one weekday."
        }
        if frequency == "hourly", let floor = limits?.minIntervalMinutes, floor > 60 {
            return "Runs must be at least \(floor) minutes apart."
        }
        return nil
    }

    private var cadence: JSONValue {
        if frequency == "cron" {
            return .object(["frequency": .string(frequency), "expression": .string(trimmed(cron))])
        }
        var values: [String: JSONValue] = [
            "frequency": .string(frequency), "hour": .number(Double(frequency == "hourly" ? 0 : hour)), "minute": .number(Double(minute))
        ]
        if frequency == "weekly" {
            values["daysOfWeek"] = .array(days.sorted().map { .number(Double($0)) })
        }
        return .object(values)
    }

    public func request(original: ScheduleDTO?, limits: ScheduleLimitsDTO?, requestID: UUID) throws -> APIRequest<ScheduleDTO> {
        guard problem(original: original, limits: limits) == nil,
              limits?.projectId == nil || limits?.projectId == project else {
            throw LibreChatProtocolError.invalidResponse
        }
        var fields: [String: JSONValue] = [:]
        let previous = original.map { ScheduleDraft($0, limits: limits) }
        if previous?.files != files, original != nil || !files.isEmpty {
            fields["file_ids"] = .array(files.map(JSONValue.string))
        }
        if previous?.name != name { fields["name"] = .string(trimmed(name)) }
        if previous?.prompt != prompt { fields["prompt"] = .string(trimmed(prompt)) }
        if previous?.agent != agent { fields["agent_id"] = .string(agent) }
        if previous?.zone != zone { fields["timezone"] = .string(zone) }
        if previous?.cadence != cadence { fields["cadence"] = cadence }
        if previous?.enabled != enabled { fields["enabled"] = .bool(enabled) }
        if previous?.strict != strict { fields["mcpStrict"] = .bool(strict) }
        if limits?.projectId == nil, previous?.project != project, original != nil || !project.isEmpty {
            fields["chatProjectId"] = project.isEmpty ? .null : .string(project)
        }
        if workspaces != original?.codeWorkspaces {
            fields["codeWorkspaces"] = try ScheduleAuthorization.roots(workspaces)
        }
        if let authorization { fields["authorization"] = .object(authorization.payload) }
        if let original {
            guard !fields.isEmpty,
                  original.target != "fixed" || (previous?.agent == agent && previous?.project == project) else {
                throw LibreChatProtocolError.invalidResponse
            }
            if let revision = original.configRevision { fields["expectedConfigRevision"] = .number(Double(revision)) }
            return try APIRequest(method: .patch, path: "api/schedules/\(original.id)",
                                  pathComponents: ["api", "schedules", original.id], body: fields, retryPolicy: .never)
        }
        fields["target"] = .string(chat.isEmpty ? "new" : "fixed")
        if !chat.isEmpty { fields["targetConversationId"] = .string(chat) }
        fields["clientRequestId"] = .string(requestID.uuidString)
        return try APIRequest(path: "api/schedules", body: fields, retryPolicy: .never)
    }
}

extension LibreChatSchedulesAPI {
    public static func delete(_ item: ScheduleDTO) -> APIRequest<ScheduleDeletionDTO> {
        APIRequest(method: .delete, path: "api/schedules/\(item.id)",
                   pathComponents: ["api", "schedules", item.id], retryPolicy: .never)
    }
}

public struct ScheduleChatPage: Decodable, Sendable {
    public struct Row: Decodable, Sendable {
        public let conversationId: String?
        public let title: String?
        public let agent_id: String?
        public let chatProjectId: String?
        public let endpoint: String?
        public let expiredAt: JSONValue?
        public let retentionDeadline: JSONValue?
        public let isTemporary: Bool?
    }

    public let conversations: [Row]
    public let nextCursor: String?

    public func choices(agent: String, project: String) -> [(String, String)] {
        conversations.compactMap { row in
            guard row.agent_id == agent, row.endpoint == "agents", row.expiredAt == nil,
                  row.retentionDeadline == nil, row.isTemporary != true,
                  (row.chatProjectId ?? "") == project, let id = row.conversationId,
                  UUID(uuidString: id) != nil else { return nil }
            return (id, row.title ?? "Untitled")
        }
    }

    public static func page(project: String, cursor: String?) -> APIRequest<Self> {
        var query = [URLQueryItem(name: "endpoints", value: "agents"),
                     URLQueryItem(name: "isArchived", value: "false"),
                     URLQueryItem(name: "projectId", value: project.isEmpty ? "unassigned" : project)]
        if let cursor { query.append(.init(name: "cursor", value: cursor)) }
        return APIRequest(path: "api/convos", queryItems: query)
    }
}
