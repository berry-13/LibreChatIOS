import Foundation
import LibreChatProtocol

struct EventDirectory: Sendable {
    let access: EventSetup.Access
    let sources: EventSetup.Sources
    let connections: EventSetup.Connections
}

enum EventChange: Sendable {
    case create(String), connect(String)
    case rotate(EventSetup.Source), retire(EventSetup.Source), delete(EventSetup.Source)
    case mark(EventSetup.Connection), disconnect(EventSetup.Connection)
}

extension LibreChatRepository {
    private func checkSetup(_ context: EventContext) throws {
        try Task.checkCancellation()
        guard context == setupContext, context.account == accountID, context.profile == profile.id,
              context.role == activeUserRole else { throw CancellationError() }
    }

    private func sendSetup<T>(_ request: APIRequest<T>, _ context: EventContext) async throws -> T {
        try checkSetup(context)
        do {
            let result = try await runtime.restClient.send(request)
            try checkSetup(context)
            return result
        } catch {
            try checkSetup(context)
            throw error
        }
    }

    func setupRead<T>(_ request: APIRequest<T>, _ context: EventContext) async throws -> T {
        guard request.method == .get else { throw LibreChatProtocolError.invalidResponse }
        return try await sendSetup(request, context)
    }

    func directory(_ context: EventContext) async throws -> EventDirectory? {
        let grants = try await setupRead(EventSetup.access, context)
        guard grants.canList else { return nil }
        async let sources = setupRead(EventSetup.sources, context)
        async let connections = setupRead(EventSetup.connections, context)
        return try await EventDirectory(access: grants, sources: sources, connections: connections)
    }

    func applyEventChange(_ change: EventChange, in context: EventContext) async throws -> EventSetup.Issued? {
        let invalid = LibreChatProtocolError.invalidResponse
        guard setupMutation == nil else { throw invalid }
        let operation = UUID()
        setupMutation = operation
        defer { if setupMutation == operation { setupMutation = nil } }
        guard let latest = try await directory(context) else { throw invalid }
        let manager = latest.access.manage
        switch change {
        case .connect(let value):
            guard latest.connections.tokens == true else { throw invalid }
            let added = try await sendSetup(EventSetup.connect(value), context)
            guard added.token else { throw invalid }
        case .create(let name):
            guard manager, latest.sources.room else { throw invalid }
            return try await sendSetup(EventSetup.create(name), context)
        case .rotate(let source), .retire(let source), .delete(let source):
            guard manager, let current = latest.sources.sources.first(where: { $0.id == source.id }),
                  current.name == source.name, current.rotating == source.rotating else { throw invalid }
            switch change {
            case .rotate where !current.rotating:
                let issued = try await sendSetup(EventSetup.rotate(source.id), context)
                guard issued.source.id == source.id else { throw invalid }
                return issued
            case .retire where current.rotating:
                let result = try await sendSetup(EventSetup.retire(source.id), context)
                guard result.id == source.id, !result.rotating else { throw invalid }
            case .delete:
                let result = try await sendSetup(EventSetup.remove(.sources, id: source.id), context)
                guard result.removed, result.id == source.id else { throw invalid }
            default: throw invalid
            }
        case .mark(let connection), .disconnect(let connection):
            guard let current = latest.connections.connections.first(where: { $0.id == connection.id }),
                  current.provider == connection.provider, current.kind == connection.kind,
                  current.account.name == connection.account.name else { throw invalid }
            if case .mark = change {
                guard manager, current.held == connection.held else { throw invalid }
                let result = try await sendSetup(EventSetup.mark(current.id, suspended: !current.held), context)
                guard result.id == current.id else { throw invalid }
            } else {
                guard manager || current.canDisconnect else { throw invalid }
                let resource: EventSetup.Resource = current.token ? .tokens : .connections
                let result = try await sendSetup(EventSetup.remove(resource, id: current.id), context)
                guard result.removed, result.id == current.id else { throw invalid }
            }
        }
        return nil
    }
}

extension LibreChatRepository {
    func changeEvent(_ request: APIRequest<EmptyResponse>, context: EventContext, delivery: Bool = false) async throws {
        guard setupMutation == nil, request.retryPolicy == .never else { throw LibreChatProtocolError.invalidResponse }
        let lock = UUID()
        setupMutation = lock
        defer { if setupMutation == lock { setupMutation = nil } }
        if delivery {
            guard try await setupRead(EventSetup.access, context).manage else { throw LibreChatProtocolError.invalidResponse }
        } else {
            guard eventContext == context, context.create || request.method == .delete,
                  let setupContext, setupContext.account == context.account, setupContext.profile == context.profile,
                  setupContext.role == context.role else { throw LibreChatProtocolError.invalidResponse }
        }
        guard setupMutation == lock, let setupContext else { throw CancellationError() }
        _ = try await sendSetup(request, setupContext)
    }
}
