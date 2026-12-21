import Foundation
import LibreChatDomain
import LibreChatProtocol

struct ScheduleContext: Equatable, Sendable {
    let profile: ServerProfileID
    let account: AccountID
    let role: String
    let canManage: Bool
}

extension LibreChatRepository {
    private func checkSchedules(_ context: ScheduleContext) throws {
        try Task.checkCancellation()
        guard context == scheduleContext, profile.id == context.profile,
              accountID == context.account, activeUserRole == context.role,
              LibreChatSchedulesAPI.available(config: startupConfiguration)
        else { throw CancellationError() }
    }

    func schedules<Response>(_ request: APIRequest<Response>, in context: ScheduleContext) async throws -> Response {
        try checkSchedules(context)
        let mutation = request.method == .get ? nil : UUID()
        if let mutation {
            guard context.canManage, scheduleMutation == nil else { throw LibreChatProtocolError.invalidResponse }
            scheduleMutation = mutation
        }
        defer {
            if let mutation, scheduleMutation == mutation { scheduleMutation = nil }
        }
        do {
            let response = try await runtime.restClient.send(request)
            try checkSchedules(context)
            return response
        } catch {
            try checkSchedules(context)
            throw error
        }
    }

    func scheduleChat(_ id: String, in context: ScheduleContext) async throws -> LibreChatDomain.Conversation {
        try checkSchedules(context)
        do {
            let chat = try await conversation(id: ConversationID(rawValue: id))
            try checkSchedules(context)
            return chat
        } catch {
            try checkSchedules(context)
            throw error
        }
    }
}

extension LibreChatRepository {
    func scheduleAgents(_ context: ScheduleContext, cursor: String?) async throws -> ChatAgentPage {
        try checkSchedules(context)
        let page = try await agents(cursor: cursor, limit: 50)
        try checkSchedules(context)
        return page
    }

    func scheduleProjects(_ context: ScheduleContext, cursor: String?) async throws -> ChatProjectPage {
        try checkSchedules(context)
        let page = try await projects(options: .init(cursor: cursor, limit: 50))
        try checkSchedules(context)
        return page
    }
}
