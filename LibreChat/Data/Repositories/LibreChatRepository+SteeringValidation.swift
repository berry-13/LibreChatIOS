import Foundation
import LibreChatDomain
import LibreChatProtocol

extension LibreChatRepository {
    func steeringLane(for handle: GenerationHandle) -> SteeringControlLane {
        if let lane = steeringControlLanes[handle] { return lane }
        let lane = SteeringControlLane()
        steeringControlLanes[handle] = lane
        return lane
    }

    func validateSteerSubmission(_ request: GenerationSteerRequest) throws -> String {
        _ = try activeSteeringSnapshot(
            profileID: request.profileID,
            accountID: request.accountID,
            conversationID: request.conversationID,
            handle: request.handle
        )
        guard Self.isValidSteeringIdentifier(request.clientSteerID) else {
            throw GenerationSteeringError.invalidClientSteerID
        }
        let normalized = request.text
            .replacingOccurrences(of: "\0", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.isEmpty else { throw GenerationSteeringError.emptyText }
        guard normalized.utf16.count <= 16_000 else {
            throw GenerationSteeringError.textTooLong(maximumUTF16Length: 16_000)
        }
        return normalized
    }

    func validateSteerControl(_ request: GenerationSteerControlRequest) throws {
        _ = try activeSteeringSnapshot(
            profileID: request.profileID,
            accountID: request.accountID,
            conversationID: request.conversationID,
            handle: request.handle
        )
        guard Self.isValidSteeringIdentifier(request.clientSteerID) else {
            throw GenerationSteeringError.invalidClientSteerID
        }
        guard Self.isValidSteeringIdentifier(request.steerID) else {
            throw GenerationSteeringError.invalidSteerID
        }
    }

    func validateRecoverableSteerDiscard(
        _ request: RecoverableSteerDiscardRequest
    ) async throws -> String {
        guard let currentAccountID = accountID else {
            throw LibreChatProtocolError.unauthorized
        }
        let handle = request.sourceHandle
        guard request.profileID == profile.id,
              request.accountID == currentAccountID,
              handle.profileID == request.profileID,
              handle.accountID == request.accountID,
              handle.conversationID == request.conversationID else {
            throw RecoverableSteerDiscardError.contextMismatch
        }
        let rawConversationID = request.conversationID.rawValue
        guard !request.conversationID.isLocalDraft,
              !rawConversationID.isEmpty,
              rawConversationID == rawConversationID.trimmingCharacters(in: .whitespacesAndNewlines),
              handle.streamID == rawConversationID else {
            throw RecoverableSteerDiscardError.invalidConversation
        }
        guard handle.generationCreatedAt.map({ $0 >= 0 }) == true else {
            throw RecoverableSteerDiscardError.invalidGenerationEpoch
        }
        guard handle.protocolVersion == Self.generationProtocolVersion,
              let capabilities = profile.capabilities,
              case let .resumable(version) = capabilities.generation,
              version == Self.generationProtocolVersion else {
            throw RecoverableSteerDiscardError.protocolMismatch
        }
        guard Self.isValidRecoverableServerSteerID(request.identity.id) else {
            throw RecoverableSteerDiscardError.invalidSteerID
        }
        guard let clientSteerID = request.identity.clientSteerID,
              Self.isValidSteeringIdentifier(clientSteerID) else {
            throw RecoverableSteerDiscardError.invalidClientSteerID
        }
        let batches = try await cache.terminalSteerRecoveries(
            profileID: request.profileID,
            accountID: request.accountID,
            conversationID: request.conversationID
        )
        guard let exactBatch = batches.first(where: { $0.handle == handle }),
              exactBatch.steers.contains(where: { $0.recoveryIdentity == request.identity }) else {
            throw RecoverableSteerDiscardError.sourceNotRecoverable
        }
        return clientSteerID
    }

    func activeSteeringSnapshot(
        profileID: ServerProfileID,
        accountID requestedAccountID: AccountID,
        conversationID: ConversationID,
        handle: GenerationHandle
    ) throws -> GenerationSnapshot {
        guard let currentAccountID = accountID else {
            throw LibreChatProtocolError.unauthorized
        }
        guard profileID == profile.id,
              requestedAccountID == currentAccountID,
              handle.profileID == profileID,
              handle.accountID == requestedAccountID,
              handle.conversationID == conversationID else {
            throw GenerationSteeringError.contextMismatch
        }
        let rawConversationID = conversationID.rawValue
        guard !conversationID.isLocalDraft,
              !rawConversationID.isEmpty,
              rawConversationID == rawConversationID.trimmingCharacters(in: .whitespacesAndNewlines),
              handle.streamID == rawConversationID else {
            throw GenerationSteeringError.invalidConversation
        }
        _ = try steeringEpoch(for: handle)
        guard handle.protocolVersion == Self.generationProtocolVersion else {
            throw GenerationSteeringError.protocolMismatch
        }
        guard let capabilities = profile.capabilities,
              case let .resumable(version) = capabilities.generation,
              version == Self.generationProtocolVersion else {
            throw GenerationSteeringError.protocolMismatch
        }
        guard let snapshot = latestSnapshots[handle],
              !snapshot.state.isTerminal else {
            throw GenerationSteeringError.inactiveGeneration
        }
        if case .stopping = snapshot.state {
            throw GenerationSteeringError.inactiveGeneration
        }
        return snapshot
    }

    func steeringEpoch(for handle: GenerationHandle) throws -> Int64 {
        guard let epoch = handle.generationCreatedAt, epoch >= 0 else {
            throw GenerationSteeringError.invalidGenerationEpoch
        }
        return epoch
    }

    private static func isValidSteeringIdentifier(_ value: String) -> Bool {
        guard (1...128).contains(value.utf8.count) else { return false }
        return value.unicodeScalars.allSatisfy { scalar in
            switch scalar.value {
            case 48...57, 65...90, 97...122, 45, 95: true
            default: false
            }
        }
    }

    private static func isValidRecoverableServerSteerID(_ value: String) -> Bool {
        guard (1...128).contains(value.utf8.count) else { return false }
        return value.unicodeScalars.allSatisfy { scalar in
            switch scalar.value {
            case 48...57, 65...90, 97...122, 45, 58, 95: true
            default: false
            }
        }
    }

    func executeSteeringRequest<Response: Decodable & Sendable>(
        _ request: APIRequest<Response>,
        validatesStatus: Bool = true
    ) async throws -> HTTPResponse {
        try await runtime.restClient.rawResponse(
            method: request.method,
            path: request.path,
            pathComponents: request.pathComponents,
            queryItems: request.queryItems,
            headers: request.headers,
            body: request.body,
            authorized: request.authorization == .bearer,
            retryPolicy: request.retryPolicy,
            validatesStatus: validatesStatus
        )
    }

    static func steeringUncertainty(
        for error: LibreChatProtocolError,
        clientSteerID: String,
        steerID: String? = nil
    ) -> SteeringDeliveryUncertainty? {
        let reason: SteeringDeliveryUncertainty.Reason
        switch error {
        case .transport, .invalidResponse:
            reason = .transport
        case let .httpStatus(status, _, _) where (500..<600).contains(status):
            reason = .server(status: status, code: nil)
        case .serverNotReady:
            reason = .server(status: 503, code: "SERVER_NOT_READY")
        default:
            return nil
        }
        return SteeringDeliveryUncertainty(
            clientSteerID: clientSteerID,
            steerID: steerID,
            reason: reason
        )
    }

    static func recoverableDiscardOutcome(
        for error: LibreChatProtocolError,
        clientSteerID: String,
        steerID: String
    ) -> RecoverableSteerDiscardOutcome? {
        switch error {
        case .unauthorized:
            return .unauthorized
        case let .generationConflict(details):
            return .conflict(code: boundedSteeringCode(details.code))
        case let .httpStatus(status, _, _) where status == 409:
            return .conflict(code: nil)
        default:
            guard let uncertainty = steeringUncertainty(
                for: error,
                clientSteerID: clientSteerID,
                steerID: steerID
            ) else { return nil }
            return .deliveryUncertain(uncertainty)
        }
    }

    private static func boundedSteeringCode(_ value: String?) -> String? {
        guard let value,
              (1...128).contains(value.utf8.count),
              value.unicodeScalars.allSatisfy({ scalar in
                  switch scalar.value {
                  case 48...57, 65...90, 95: true
                  default: false
                  }
              }) else { return nil }
        return value
    }
}
