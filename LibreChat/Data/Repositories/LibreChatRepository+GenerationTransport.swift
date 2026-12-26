import Foundation
import LibreChatDomain
import LibreChatProtocol
import OSLog

extension LibreChatRepository {
    func streamRequest(handle: GenerationHandle, resume: Bool) async throws -> URLRequest {
        guard handle.profileID == profile.id,
              handle.accountID == (try activeAccountID()) else {
            throw LibreChatProtocolError.unsupported(
                "This reply belongs to another account. Switch to that account to continue it."
            )
        }
        var query = [URLQueryItem(name: "generationProtocolVersion", value: String(handle.protocolVersion))]
        if let created = handle.generationCreatedAt {
            query.insert(URLQueryItem(name: "generationCreatedAt", value: String(created)), at: 0)
        }
        if resume { query.append(URLQueryItem(name: "resume", value: "true")) }
        var request = try await runtime.transport.request(
            method: .get,
            // The stream id is server data; the component form is encoded
            // exactly once and rejects dot-only traversal values.
            path: "api/agents/chat/stream/\(handle.streamID)",
            pathComponents: ["api", "agents", "chat", "stream", handle.streamID],
            queryItems: query,
            headers: [
                "Accept": "text/event-stream",
                Self.generationProtocolHeader: String(handle.protocolVersion)
            ]
        )
        do {
            request.setValue(try await runtime.authSession.authorizationValue(), forHTTPHeaderField: "Authorization")
        } catch {
            _ = try await runtime.authSession.refresh()
            request.setValue(try await runtime.authSession.authorizationValue(), forHTTPHeaderField: "Authorization")
        }
        return request
    }

    func generationStatus(for handle: GenerationHandle) async throws -> GenerationStatusDTO {
        try await generationStatus(
            conversationID: handle.conversationID,
            protocolVersion: handle.protocolVersion
        )
    }

    func generationStatus(
        conversationID: ConversationID,
        protocolVersion: Int
    ) async throws -> GenerationStatusDTO {
        let request = APIRequest<GenerationStatusDTO>(
            // The conversation id is server data; the component form is
            // encoded exactly once and rejects dot-only traversal values.
            path: "api/agents/chat/status/\(conversationID.rawValue)",
            pathComponents: ["api", "agents", "chat", "status", conversationID.rawValue],
            queryItems: [URLQueryItem(name: "generationProtocolVersion", value: String(protocolVersion))],
            headers: [Self.generationProtocolHeader: String(protocolVersion)],
            retryPolicy: .idempotent(maximumAttempts: 2)
        )
        return try await runtime.restClient.send(request)
    }

    /// Returns only a generation that an authoritative v2 status query proves
    /// is the active winner for this exact start receipt. The returned handle
    /// is never the losing request's client ID, so it cannot be mistaken for
    /// a successful original send.
    func provenWinnerHandoff(
        receipt: GenerationStartResponseDTO,
        requestedConversationID: ConversationID,
        expectedPredecessorCreatedAt: Int64?
    ) async throws -> GenerationHandle? {
        guard let receiptStreamID = receipt.streamID,
              !receiptStreamID.isEmpty,
              let receiptConversationID = receipt.conversationID,
              receiptConversationID == requestedConversationID.rawValue,
              let receiptCreatedAt = receipt.generationCreatedAt,
              receiptCreatedAt >= 0,
              receipt.generationProtocolVersion == Self.generationProtocolVersion else {
            return nil
        }
        do {
            let status = try await generationStatus(
                conversationID: requestedConversationID,
                protocolVersion: Self.generationProtocolVersion
            )
            guard status.active,
                  status.status == "running" || status.status == "requires_action",
                  status.generationProtocolVersion == Self.generationProtocolVersion,
                  status.streamID == receiptStreamID,
                  receiptStreamID == requestedConversationID.rawValue,
                  status.createdAt == receiptCreatedAt else {
                return nil
            }
            if receipt.status == "predecessor_mismatch" {
                guard let expectedPredecessorCreatedAt,
                      receiptCreatedAt != expectedPredecessorCreatedAt else {
                    return nil
                }
            }

            let accountID = try activeAccountID()
            let coordinatesMatch: (GenerationHandle) -> Bool = { handle in
                handle.profileID == self.profile.id
                    && handle.accountID == accountID
                    && handle.conversationID == requestedConversationID
                    && handle.streamID == receiptStreamID
                    && handle.generationCreatedAt == receiptCreatedAt
                    && handle.protocolVersion == Self.generationProtocolVersion
            }
            let handle: GenerationHandle
            if let existing = latestSnapshots.keys.first(where: coordinatesMatch) {
                handle = existing
            } else if let saved = try await cache.recoverableGenerations(
                profileID: profile.id,
                accountID: accountID
            ).first(where: { coordinatesMatch($0.handle) }) {
                handle = saved.handle
                await generationSession.install(saved)
                latestSnapshots[handle] = saved
            } else {
                handle = GenerationHandle(
                    profileID: profile.id,
                    accountID: accountID,
                    clientRequestID: UUID(),
                    streamID: receiptStreamID,
                    conversationID: requestedConversationID,
                    generationCreatedAt: receiptCreatedAt,
                    protocolVersion: Self.generationProtocolVersion
                )
                let snapshot = GenerationSnapshot(handle: handle)
                try await persist(snapshot)
                await generationSession.install(snapshot)
                latestSnapshots[handle] = snapshot
            }
            initialResume[handle] = true
            return handle
        } catch LibreChatProtocolError.unauthorized {
            throw LibreChatProtocolError.unauthorized
        } catch {
            return nil
        }
    }

    func startGeneration(
        _ request: APIRequest<GenerationStartResponseDTO>,
        accountID: AccountID,
        signIn: UInt64,
        conversationID: ConversationID,
        messageID: MessageID,
        allowsActiveDeterministicRecovery: Bool,
        allowsSettledHistoryRecovery: Bool
    ) async throws -> GenerationStartResponseDTO {
        var lastAmbiguousError: LibreChatProtocolError?
        let clock = ContinuousClock()
        let readinessDeadline = clock.now.advanced(by: .seconds(120))
        var requestAttempts = 0
        var networkAttempts = 0

        startAttempts: while true {
            // Someone else may have signed in since, or be about to.
            guard self.accountID == accountID, signInEpoch == signIn else { throw CancellationError() }
            requestAttempts += 1
            do {
                return try await runtime.restClient.send(request)
            } catch let error as LibreChatProtocolError {
                if case let .generationConflict(details) = error {
                    return GenerationStartResponseDTO(
                        streamID: details.streamID,
                        conversationID: details.conversationID ?? conversationID.rawValue,
                        generationCreatedAt: details.generationCreatedAt,
                        generationProtocolVersion: details.generationProtocolVersion
                            ?? Self.generationProtocolVersion,
                        status: details.status ?? "predecessor_mismatch",
                        code: details.code,
                        predecessorVerified: details.predecessorVerified,
                        active: details.active
                    )
                }
                let fallbackDelay = min(pow(2.0, Double(requestAttempts - 1)), 8)
                let delay: Duration
                switch error {
                case .transport:
                    networkAttempts += 1
                    guard networkAttempts < 3 else { break startAttempts }
                    AppLog.generation.notice(
                        "Generation start response was ambiguous after transport failure; retrying the same idempotency key, networkAttempt=\(networkAttempts, privacy: .public)."
                    )
                    delay = .milliseconds(Int(fallbackDelay * 1_000))
                case let .serverNotReady(retryAfter):
                    let remaining = clock.now.duration(to: readinessDeadline)
                    guard remaining > .zero else { break startAttempts }
                    AppLog.generation.notice(
                        "Generation server is not ready; retrying the same idempotency key, requestAttempt=\(requestAttempts, privacy: .public)."
                    )
                    let requestedSeconds = if let retryAfter, retryAfter.isFinite {
                        min(max(0, retryAfter), 120)
                    } else {
                        fallbackDelay
                    }
                    let requested = Duration.milliseconds(
                        Int(requestedSeconds * 1_000)
                    )
                    delay = min(requested, remaining)
                default:
                    throw error
                }
                lastAmbiguousError = error
                try await generationStartSleep(delay)
            }
        }
        if let recovered = try await recoverAmbiguousStart(
            conversationID: conversationID,
            messageID: messageID,
            allowsActiveDeterministicRecovery: allowsActiveDeterministicRecovery,
            allowsSettledHistoryRecovery: allowsSettledHistoryRecovery
        ) {
            AppLog.generation.notice("Generation start ambiguity resolved through authoritative status/history reconciliation.")
            return recovered
        }
        AppLog.generation.error("Generation start ambiguity could not be resolved within the bounded retry policy.")
        throw lastAmbiguousError ?? LibreChatProtocolError.invalidResponse
    }

    private func recoverAmbiguousStart(
        conversationID: ConversationID,
        messageID: MessageID,
        allowsActiveDeterministicRecovery: Bool,
        allowsSettledHistoryRecovery: Bool
    ) async throws -> GenerationStartResponseDTO? {
        do {
            let status = try await generationStatus(
                conversationID: conversationID,
                protocolVersion: Self.generationProtocolVersion
            )
            if status.active {
                guard allowsActiveDeterministicRecovery,
                      (status.status == "running" || status.status == "requires_action"),
                      let streamID = status.streamID,
                      streamID == conversationID.rawValue,
                      let createdAt = status.createdAt,
                      createdAt >= 0,
                      status.generationProtocolVersion == Self.generationProtocolVersion else {
                    return nil
                }
                return GenerationStartResponseDTO(
                    streamID: streamID,
                    conversationID: conversationID.rawValue,
                    generationCreatedAt: createdAt,
                    generationProtocolVersion: Self.generationProtocolVersion,
                    status: "resumed"
                )
            }
            if status.status == "aborted" || status.status == "error" {
                return GenerationStartResponseDTO(
                    streamID: nil,
                    conversationID: conversationID.rawValue,
                    generationCreatedAt: status.createdAt,
                    generationProtocolVersion: Self.generationProtocolVersion,
                    status: status.status
                )
            }
            guard status.status == "complete" || status.status == "settled" else {
                return nil
            }
            guard allowsSettledHistoryRecovery else { return nil }
            if try await messages(conversationID: conversationID).contains(where: { $0.id == messageID }) {
                return GenerationStartResponseDTO(
                    streamID: nil,
                    conversationID: conversationID.rawValue,
                    generationCreatedAt: nil,
                    generationProtocolVersion: Self.generationProtocolVersion,
                    status: "settled"
                )
            }
        } catch LibreChatProtocolError.unauthorized {
            throw LibreChatProtocolError.unauthorized
        } catch {
            // Recovery is best-effort: an unreachable status probe only means
            // the fast path is unavailable, so the failure is logged and the
            // caller falls back to the slower reconciliation path.
            AppLog.generation.debug("Settled-history recovery probe failed; falling back.")
        }
        return nil
    }
}
