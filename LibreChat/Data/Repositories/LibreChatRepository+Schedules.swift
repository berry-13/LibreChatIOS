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
    func checkSchedules(_ context: ScheduleContext) throws {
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

extension LibreChatRepository {
    // History and SSE can lead the occurrence registry by one publication.
    // Retry a missing read once, never a stop or decision.
    private func occurrence<T>(_ request: APIRequest<T>, in context: ScheduleContext) async throws -> T {
        guard request.method == .get else { throw LibreChatProtocolError.invalidResponse }
        do {
            return try await schedules(request, in: context)
        } catch LibreChatProtocolError.httpStatus(404, _, _) {
            try await Task.sleep(for: .milliseconds(1250))
            return try await schedules(request, in: context)
        }
    }

    func fixedStatus(_ run: ScheduleRunDTO, in context: ScheduleContext) async throws -> FixedRunStop {
        try await occurrence(run.stopStatus(), in: context)
    }

    func fixedAction(_ run: ScheduleRunDTO, in context: ScheduleContext) async throws -> FixedRunPause {
        try await occurrence(run.pausedAction(), in: context).verified(for: run)
    }

    func stopFixedRun(_ run: ScheduleRunDTO, in context: ScheduleContext) async throws {
        let target = try await schedules(run.stopStatus(), in: context)
        try checkSchedules(context)
        // The run endpoints require USE, unlike edits to a schedule (CREATE).
        _ = try await runtime.restClient.send(target.stop(run))
        try checkSchedules(context)
    }

    func followFixedRun(
        _ run: ScheduleRunDTO, in context: ScheduleContext, pause: FixedRunPause?,
        resolutions: [ToolApprovalResolution]?, answer: String?, answers: [String: String]?,
        update: @MainActor @Sendable (String) -> Void
    ) async throws -> FixedRunPause? {
        try checkSchedules(context)
        guard let chat = run.conversationId else { throw LibreChatProtocolError.invalidResponse }
        let handle = GenerationHandle(profileID: context.profile, accountID: context.account,
            clientRequestID: UUID(), streamID: chat, conversationID: .init(rawValue: chat),
            generationCreatedAt: pause?.generationCreatedAt, protocolVersion: Self.generationProtocolVersion)
        let path = pause == nil ? ["api", "schedules", "runs", run.id, "stream"]
                                : ["api", "agents", "chat", "fixed", "stream", chat]
        let headers = [Self.generationProtocolHeader: String(handle.protocolVersion)]
        var fields = headers
        fields["Accept"] = "text/event-stream"
        var response: PendingInteractionResponse?
        if let pause {
            guard let interaction = pause.interaction else { throw LibreChatProtocolError.invalidResponse }
            fields.merge(try pause.headers(chat: chat, approval: false)) { _, new in new }
            response = try await interactionPayload(interaction, handle: handle, fixedAgent: pause.agentId,
                toolResolutions: resolutions, answer: answer, batchAnswers: answers)
        }
        let request = try await runtime.transport.request(method: .get, path: path.joined(separator: "/"),
                                                          pathComponents: path, headers: fields)
        var reducer = GenerationReducer(handle: handle)
        var attached = false
        // Only retry attachment, before a response can have been sent.
        for attempt in 0...1 {
            try checkSchedules(context)
            if attempt == 1 { _ = try await runtime.authSession.refresh() }
            try checkSchedules(context)
            do {
                var authorized = request
                authorized.setValue(try await runtime.authSession.authorizationValue(), forHTTPHeaderField: "Authorization")
                try checkSchedules(context)
                let stream = await URLSessionEventStreamTransport().events(request: authorized)
                for try await frame in stream {
                    try checkSchedules(context)
                    let raw = try? JSONDecoder().decode(JSONValue.self, from: Data(frame.data.utf8))
                    if raw?["sync"]?.boolValue == true {
                        guard raw?["resumeState"]?["conversationId"]?.stringValue == chat else {
                            throw LibreChatProtocolError.invalidResponse
                        }
                        attached = true
                    }
                    guard attached else { throw LibreChatProtocolError.invalidResponse }
                    if FixedRunPause.needsRefresh(raw) {
                        guard response == nil else { throw LibreChatProtocolError.invalidResponse }
                        return try await fixedAction(run, in: context)
                    }
                    let previous = reducer.snapshot.pendingInteraction
                    for event in generationDecoder.decode(frame, conversationID: handle.conversationID) {
                        reducer.apply(event)
                        if case .failed = event.event { throw LibreChatProtocolError.invalidResponse }
                    }
                    if response == nil, let text = reducer.snapshot.response?.plainText { await update(text) }
                    if reducer.snapshot.state.isTerminal || raw?["final"]?.boolValue == true {
                        if response != nil { throw LibreChatProtocolError.invalidResponse }
                        return nil
                    }
                    if response == nil, let pending = reducer.snapshot.pendingInteraction, pending != previous {
                        return try await fixedAction(run, in: context)
                    }
                    // Claim this occurrence exactly once, only after the stream proved its chat.
                    if let pause, let body = response {
                        response = nil
                        try checkSchedules(context)
                        let resume = try APIRequest<EmptyResponse>(path: "api/agents/chat/resume",
                            headers: headers.merging(pause.headers(chat: chat, approval: true)) { _, new in new },
                            body: body, retryPolicy: .never)
                        _ = try await runtime.restClient.send(resume)
                        try checkSchedules(context)
                        await update(reducer.snapshot.response?.plainText ?? "")
                    }
                }
                throw LibreChatProtocolError.invalidResponse
            } catch LibreChatProtocolError.httpStatus(401, _, _) where !attached {
                if attempt == 1 { throw LibreChatProtocolError.unauthorized }
            } catch LibreChatProtocolError.unauthorized where !attached && attempt == 0 {
                continue
            }
        }
        throw LibreChatProtocolError.unauthorized
    }
}
