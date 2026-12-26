import Foundation
import LibreChatDomain
import LibreChatProtocol
import OSLog

extension LibreChatRepository {
    func snapshots(for handle: GenerationHandle) async -> AsyncThrowingStream<GenerationSnapshot, Error> {
        let shouldInitiallyResume = initialResume.removeValue(forKey: handle) ?? true
        return AsyncThrowingStream { continuation in
            let task = Task {
                var attempt = 0
                var resume = shouldInitiallyResume
                while !Task.isCancelled {
                    do {
                        AppLog.generation.info(
                            "Generation stream connecting; resume=\(resume, privacy: .public), reconnectAttempt=\(attempt, privacy: .public)."
                        )
                        let request = try await self.streamRequest(handle: handle, resume: resume)
                        let stream = await self.generationSession.snapshots(request: request, handle: handle)
                        var receivedTerminal = false
                        for try await snapshot in stream {
                            try Task.checkCancellation()
                            continuation.yield(snapshot)
                            self.record(snapshot)
                            await self.checkpoint(snapshot, force: Self.requiresImmediateCheckpoint(snapshot.state))
                            if snapshot.state.isTerminal {
                                AppLog.generation.info(
                                    "Generation stream reached a terminal state; kind=\(Self.logLabel(for: snapshot.state), privacy: .public)."
                                )
                                receivedTerminal = true
                                break
                            }
                        }
                        if receivedTerminal {
                            continuation.finish()
                            return
                        }
                    } catch is CancellationError {
                        continuation.finish()
                        return
                    } catch let error as LibreChatProtocolError {
                        let unauthorized = error == .unauthorized || {
                            if case .httpStatus(401, _, _) = error { return true }
                            return false
                        }()
                        if unauthorized {
                            AppLog.generation.notice("Generation stream authorization expired; requesting one serialized refresh.")
                            do { _ = try await self.runtime.authSession.refresh() } catch {
                                AppLog.generation.error("Generation stream refresh failed; the stream will close as unauthorized.")
                                continuation.finish(throwing: LibreChatProtocolError.unauthorized)
                                return
                            }
                        } else if case .httpStatus(let status, _, _) = error,
                                  status == 404 || status == 409 {
                            AppLog.generation.notice(
                                "Generation stream requires authoritative reconciliation; status=\(status, privacy: .public)."
                            )
                            do {
                                let reconciled = try await self.reconcile(handle)
                                continuation.yield(reconciled)
                            } catch {
                                let reconciling = await self.generationSession.apply(
                                    SequencedGenerationEvent(event: .terminal(.reconciliationRequired(
                                        reason: status == 409 ? "generation_replaced" : "generation_missing"
                                    ))),
                                    to: handle
                                )
                                continuation.yield(reconciling)
                                await self.checkpoint(reconciling, force: true)
                            }
                            continuation.finish()
                            return
                        } else if Self.isFatalStreamError(error) {
                            AppLog.generation.error(
                                "Generation stream rejected a non-retriable request; the handle remains recoverable."
                            )
                            continuation.finish(throwing: error)
                            return
                        }
                    } catch {
                        // A resumable handle remains recoverable after transient transport failure.
                    }

                    attempt += 1
                    AppLog.generation.notice(
                        "Generation stream reconnect scheduled; attempt=\(attempt, privacy: .public)."
                    )
                    let reconnect = SequencedGenerationEvent(event: .reconnecting(attempt: attempt))
                    let reconnecting = await self.generationSession.apply(reconnect, to: handle)
                    continuation.yield(reconnecting)
                    await self.checkpoint(reconnecting, force: true)
                    guard attempt <= 5 else {
                        AppLog.generation.error("Generation stream exhausted its bounded reconnect attempts; the handle remains recoverable.")
                        continuation.finish()
                        return
                    }
                    let base = min(pow(2.0, Double(attempt - 1)) * 0.5, 8)
                    let jitter = Double.random(in: 0...(base * 0.2))
                    try? await Task.sleep(for: .milliseconds(Int((base + jitter) * 1_000)))
                    resume = true
                }
                continuation.finish()
            }
            self.register(task: task, for: handle)
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    func resume(_ generation: GenerationHandle) async throws {
        guard generation.profileID == profile.id, generation.accountID == (try activeAccountID()) else {
            throw LibreChatProtocolError.unsupported("This reply belongs to another account. Switch to that account to continue it.")
        }
        if let saved = try await cache.recoverableGenerations(
            profileID: generation.profileID,
            accountID: generation.accountID
        ).first(where: { $0.handle == generation }) {
            await generationSession.install(saved)
            latestSnapshots[generation] = saved
        }
        initialResume[generation] = true
    }

    func reconcile(_ generation: GenerationHandle) async throws -> GenerationSnapshot {
        guard generation.profileID == profile.id,
              generation.accountID == (try activeAccountID()) else {
            throw LibreChatProtocolError.unsupported("This reply belongs to another account. Switch to that account to continue it.")
        }
        let status = try await generationStatus(for: generation)
        return try await reconcile(generation, with: status)
    }

    func recoverActiveGenerations() async throws -> [GenerationSnapshot] {
        let accountID = try activeAccountID()
        let cached = try await cache.recoverableGenerations(profileID: profile.id, accountID: accountID)
        AppLog.generation.info(
            "Generation recovery started; cachedCheckpointCount=\(cached.count, privacy: .public)."
        )

        for saved in cached {
            try Task.checkCancellation()
            guard accountID == (try activeAccountID()) else {
                throw LibreChatProtocolError.unsupported("You switched accounts while a reply was loading. Open the chat again.")
            }
            await generationSession.install(saved)
            latestSnapshots[saved.handle] = saved
            do {
                _ = try await reconcile(saved.handle)
            } catch LibreChatProtocolError.unauthorized {
                throw LibreChatProtocolError.unauthorized
            } catch {
                // A local checkpoint remains recoverable when status is temporarily unavailable.
            }
        }

        let activeJobs: ActiveGenerationJobsDTO
        do {
            let request = APIRequest<ActiveGenerationJobsDTO>(
                path: "api/agents/chat/active",
                headers: [Self.generationProtocolHeader: String(Self.generationProtocolVersion)],
                retryPolicy: .idempotent(maximumAttempts: 2)
            )
            activeJobs = try await runtime.restClient.send(request)
            AppLog.generation.info(
                "Generation recovery discovery completed; activeJobCount=\(activeJobs.activeJobIDs.count, privacy: .public)."
            )
        } catch LibreChatProtocolError.unauthorized {
            throw LibreChatProtocolError.unauthorized
        } catch let error as LibreChatProtocolError {
            switch error {
            case .transport, .httpStatus(404, _, _), .httpStatus(405, _, _):
                return latestSnapshots.values
                    .filter { !$0.state.isTerminal }
                    .sorted { $0.updatedAt > $1.updatedAt }
            default:
                throw error
            }
        }

        for identifier in Set(activeJobs.activeJobIDs) where !identifier.isEmpty && identifier != "new" {
            try Task.checkCancellation()
            guard accountID == (try activeAccountID()) else {
                throw LibreChatProtocolError.unsupported("You switched accounts while a reply was loading. Open the chat again.")
            }
            let conversationID = ConversationID(rawValue: identifier)
            let status: GenerationStatusDTO
            do {
                status = try await generationStatus(
                    conversationID: conversationID,
                    protocolVersion: Self.generationProtocolVersion
                )
            } catch LibreChatProtocolError.unauthorized {
                throw LibreChatProtocolError.unauthorized
            } catch {
                continue
            }

            try Task.checkCancellation()
            guard accountID == (try activeAccountID()) else {
                throw LibreChatProtocolError.unsupported("You switched accounts while a reply was loading. Open the chat again.")
            }
            guard status.active,
                  status.status == "running" || status.status == "requires_action",
                  let streamID = status.streamID,
                  streamID == identifier,
                  let createdAt = status.createdAt,
                  createdAt >= 0,
                  status.generationProtocolVersion == Self.generationProtocolVersion else {
                continue
            }

            let handle = latestSnapshots.keys.first {
                $0.conversationID == conversationID
                    && $0.streamID == streamID
                    && $0.generationCreatedAt == createdAt
                    && $0.protocolVersion == Self.generationProtocolVersion
            } ?? GenerationHandle(
                profileID: profile.id,
                accountID: accountID,
                clientRequestID: UUID(),
                streamID: streamID,
                conversationID: conversationID,
                generationCreatedAt: createdAt,
                protocolVersion: Self.generationProtocolVersion
            )

            _ = try await reconcile(handle, with: status)
        }

        return latestSnapshots.values
            .filter { !$0.state.isTerminal }
            .sorted { $0.updatedAt > $1.updatedAt }
    }

    func reconcile(
        _ generation: GenerationHandle,
        with status: GenerationStatusDTO
    ) async throws -> GenerationSnapshot {
        guard generation.profileID == profile.id,
              generation.accountID == (try activeAccountID()) else {
            throw LibreChatProtocolError.unsupported("This reply belongs to another account. Switch to that account to continue it.")
        }
        var snapshot = await generationSession.snapshot(for: generation) ?? GenerationSnapshot(handle: generation)

        if status.active {
            guard status.generationProtocolVersion == generation.protocolVersion,
                  status.streamID == generation.streamID,
                  let currentCreatedAt = status.createdAt,
                  currentCreatedAt >= 0,
                  let expectedCreatedAt = generation.generationCreatedAt else {
                // Do not let a malformed or different active status overwrite
                // this saved epoch's response/pending-action state.
                throw LibreChatProtocolError.invalidResponse
            }
            if currentCreatedAt != expectedCreatedAt {
                AppLog.generation.notice("Generation reconciliation found a different epoch; marking the saved handle superseded.")
                snapshot.state = .superseded
                snapshot.pendingInteraction = nil
                snapshot.updatedAt = Date()
                try await persist(snapshot)
                await generationSession.install(snapshot)
                latestSnapshots[generation] = snapshot
                return snapshot
            }
            if let event = generationDecoder.synchronizationEvent(from: status) {
                snapshot = await generationSession.apply(event, to: generation)
            }
            if case .awaitingApproval = snapshot.state {
                // The status payload restored a durable interaction that should remain actionable.
            } else {
                snapshot.state = .reconciling
            }
            snapshot.updatedAt = Date()
            try await persist(snapshot)
            await generationSession.install(snapshot)
            latestSnapshots[generation] = snapshot
            AppLog.generation.info(
                "Generation reconciliation restored an active state; kind=\(Self.logLabel(for: snapshot.state), privacy: .public)."
            )
            return snapshot
        }

        if let recoveryEvent = generationDecoder.recoverableSteersEvent(from: status.unrecoveredSteers) {
            snapshot = await generationSession.apply(recoveryEvent, to: generation)
        }

        let history: [ChatMessage]
        do {
            history = try await messages(conversationID: generation.conversationID)
        } catch LibreChatProtocolError.unauthorized {
            throw LibreChatProtocolError.unauthorized
        } catch {
            history = []
        }
        let responseMessageID = status.resumeState?.objectValue?["responseMessageId"]?.stringValue
            .map(MessageID.init(rawValue:))
        let response = responseMessageID.flatMap { responseID in
            history.first { $0.id == responseID }
        }
        if let response { snapshot.response = response }
        switch status.status {
        case "aborted":
            snapshot.state = .aborted
        case "error":
            snapshot.state = .failed(GenerationFailure(
                code: "generation_failed",
                message: "LibreChat could not complete this response.",
                isRecoverable: false
            ))
        default:
            snapshot.state = snapshot.stopRequestedAt == nil ? .completed : .aborted
        }
        snapshot.pendingInteraction = nil
        snapshot.updatedAt = Date()
        try await persist(snapshot)
        await generationSession.install(snapshot)
        latestSnapshots[generation] = snapshot
        AppLog.generation.info(
            "Generation reconciliation reached a terminal state; kind=\(Self.logLabel(for: snapshot.state), privacy: .public)."
        )
        return snapshot
    }
}
