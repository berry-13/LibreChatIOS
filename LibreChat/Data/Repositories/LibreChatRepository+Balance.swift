import Foundation
import LibreChatDomain
import LibreChatProtocol

extension LibreChatRepository {
    /// The signed-in account's balance, or nil when the server keeps none
    /// for it (balances off for this account, or no record yet).
    func balance() async throws -> UserBalance? {
        do {
            let response = try await runtime.restClient.rawResponse(
                method: .get,
                path: "api/balance",
                authorized: true,
                retryPolicy: .idempotent(maximumAttempts: 2)
            )
            return try LibreChatBalanceAPI.balance(from: response)
        } catch LibreChatProtocolError.httpStatus(404, _, _) {
            return nil
        }
    }

    func banner() async throws -> ServerBanner? {
        let response = try await runtime.restClient.rawResponse(
            method: .get,
            path: "api/banner",
            authorized: true,
            retryPolicy: .idempotent(maximumAttempts: 2)
        )
        return try LibreChatBalanceAPI.banner(from: response.data)
    }
}
