import Foundation
import LibreChatProtocol

struct ChannelClient: Sendable {
    let owner: ReviewOwner
    let repository: LibreChatRepository
    let accountName: String
    let onUnauthorized: @MainActor () async -> Void

    func read<T: Decodable & Sendable>(_ path: [String], _ query: [String: String] = [:]) async throws -> T {
        try await repository.channel(ChannelAPI.request(path, query: query), owner)
    }

    func write<T: Decodable & Sendable>(_ path: [String], _ method: HTTPMethod,
                                        _ fields: [String: JSONValue]) async throws -> T {
        try await repository.channel(ChannelAPI.request(path, method: method, fields: fields), owner)
    }
}

extension LibreChatRepository {
    func channel<T>(_ request: APIRequest<T>, _ owner: ReviewOwner) async throws -> T {
        func check() throws {
            try Task.checkCancellation()
            guard profile.id == owner.profile, profile.baseURL == owner.server, accountID == owner.account else {
                throw CancellationError()
            }
        }
        try check()
        let key = UUID()
        if request.method != .get {
            guard channelMutation == nil else { throw LibreChatProtocolError.invalidResponse }
            channelMutation = key
        }
        defer { if channelMutation == key { channelMutation = nil } }
        do {
            let result = try await runtime.restClient.send(request)
            try check()
            return result
        } catch {
            try check()
            throw error
        }
    }
}
