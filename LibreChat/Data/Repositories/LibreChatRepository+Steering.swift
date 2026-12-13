import Foundation
import LibreChatDomain
import LibreChatProtocol
import OSLog

extension LibreChatRepository {
    // MARK: - Protocol-v2 generation steering controls

    func submitSteer(
        _ request: GenerationSteerRequest
    ) async throws -> GenerationSteerSubmissionOutcome {
        let normalizedText = try validateSteerSubmission(request)
        let lane = steeringLane(for: request.handle)
        await lane.acquire()
        do {
            // Waiting for another exact-handle mutation is pre-dispatch. A
            // cancelled waiter must never wake later and send unexpectedly.
            try Task.checkCancellation()
            // Revalidate after waiting. A terminal/replacement event must not
            // retarget this caller-owned operation to a newer generation.
            _ = try activeSteeringSnapshot(
                profileID: request.profileID,
                accountID: request.accountID,
                conversationID: request.conversationID,
                handle: request.handle
            )
            let epoch = try steeringEpoch(for: request.handle)
            let apiRequest = try LibreChatSteeringAPI.submit(
                conversationID: request.conversationID,
                generationCreatedAt: epoch,
                clientSteerID: request.clientSteerID,
                text: normalizedText,
                preempt: request.preempt
            )
            let response: HTTPResponse
            do {
                response = try await executeSteeringRequest(apiRequest)
            } catch is CancellationError {
                await lane.release()
                return .deliveryUncertain(SteeringDeliveryUncertainty(
                    clientSteerID: request.clientSteerID,
                    reason: .transport
                ))
            } catch let error as LibreChatProtocolError {
                if let uncertainty = Self.steeringUncertainty(
                    for: error,
                    clientSteerID: request.clientSteerID
                ) {
                    await lane.release()
                    return .deliveryUncertain(uncertainty)
                }
                throw error
            }

            let outcome: GenerationSteerSubmissionOutcome
            do {
                let dto = try JSONDecoder().decode(GenerationSteerReceiptDTO.self, from: response.data)
                outcome = try dto.domainOutcome(
                    statusCode: response.statusCode,
                    expectedConversationID: request.conversationID,
                    clientSteerID: request.clientSteerID,
                    expectedProtocolVersion: Self.generationProtocolVersion
                )
            } catch {
                await lane.release()
                return .deliveryUncertain(SteeringDeliveryUncertainty(
                    clientSteerID: request.clientSteerID,
                    reason: .invalidAcknowledgement
                ))
            }

            switch outcome {
            case let .queued(receipt), let .replayed(receipt):
                await installAcceptedSteer(
                    receipt,
                    normalizedText: normalizedText,
                    handle: request.handle
                )
            case let .leftover(receipt):
                await installReceiptLeftover(
                    receipt,
                    normalizedText: normalizedText,
                    handle: request.handle
                )
            case .settled, .deliveryUncertain:
                break
            }
            await lane.release()
            return outcome
        } catch {
            await lane.release()
            throw error
        }
    }

    func cancelSteer(
        _ request: GenerationSteerControlRequest
    ) async throws -> GenerationSteerCancelOutcome {
        try validateSteerControl(request)
        let lane = steeringLane(for: request.handle)
        await lane.acquire()
        do {
            try Task.checkCancellation()
            _ = try activeSteeringSnapshot(
                profileID: request.profileID,
                accountID: request.accountID,
                conversationID: request.conversationID,
                handle: request.handle
            )
            let apiRequest = try LibreChatSteeringAPI.cancel(
                conversationID: request.conversationID,
                generationCreatedAt: try steeringEpoch(for: request.handle),
                steerID: request.steerID,
                clientSteerID: request.clientSteerID
            )
            let response: HTTPResponse
            do {
                response = try await executeSteeringRequest(apiRequest)
            } catch is CancellationError {
                await lane.release()
                return .deliveryUncertain(SteeringDeliveryUncertainty(
                    clientSteerID: request.clientSteerID,
                    steerID: request.steerID,
                    reason: .transport
                ))
            } catch let error as LibreChatProtocolError {
                if let uncertainty = Self.steeringUncertainty(
                    for: error,
                    clientSteerID: request.clientSteerID,
                    steerID: request.steerID
                ) {
                    await lane.release()
                    return .deliveryUncertain(uncertainty)
                }
                throw error
            }
            let outcome: GenerationSteerCancelOutcome
            do {
                outcome = try JSONDecoder()
                    .decode(GenerationSteerCancelResponseDTO.self, from: response.data)
                    .domainOutcome(
                        statusCode: response.statusCode,
                        expectedProtocolVersion: Self.generationProtocolVersion
                    )
            } catch {
                await lane.release()
                return .deliveryUncertain(SteeringDeliveryUncertainty(
                    clientSteerID: request.clientSteerID,
                    steerID: request.steerID,
                    reason: .invalidAcknowledgement
                ))
            }
            if case .removed = outcome {
                await removeAcceptedCancelledSteer(request)
            }
            await lane.release()
            return outcome
        } catch {
            await lane.release()
            throw error
        }
    }

    func armSteer(
        _ request: GenerationSteerControlRequest
    ) async throws -> GenerationSteerArmOutcome {
        try validateSteerControl(request)
        let lane = steeringLane(for: request.handle)
        await lane.acquire()
        do {
            try Task.checkCancellation()
            _ = try activeSteeringSnapshot(
                profileID: request.profileID,
                accountID: request.accountID,
                conversationID: request.conversationID,
                handle: request.handle
            )
            let apiRequest = try LibreChatSteeringAPI.arm(
                conversationID: request.conversationID,
                generationCreatedAt: try steeringEpoch(for: request.handle),
                steerID: request.steerID,
                clientSteerID: request.clientSteerID
            )
            let response: HTTPResponse
            do {
                response = try await executeSteeringRequest(apiRequest)
            } catch is CancellationError {
                await lane.release()
                return .deliveryUncertain(SteeringDeliveryUncertainty(
                    clientSteerID: request.clientSteerID,
                    steerID: request.steerID,
                    reason: .transport
                ))
            } catch let error as LibreChatProtocolError {
                if let uncertainty = Self.steeringUncertainty(
                    for: error,
                    clientSteerID: request.clientSteerID,
                    steerID: request.steerID
                ) {
                    await lane.release()
                    return .deliveryUncertain(uncertainty)
                }
                throw error
            }
            let outcome: GenerationSteerArmOutcome
            do {
                outcome = try JSONDecoder()
                    .decode(GenerationSteerArmResponseDTO.self, from: response.data)
                    .domainOutcome(
                        statusCode: response.statusCode,
                        expectedProtocolVersion: Self.generationProtocolVersion
                    )
            } catch {
                await lane.release()
                return .deliveryUncertain(SteeringDeliveryUncertainty(
                    clientSteerID: request.clientSteerID,
                    steerID: request.steerID,
                    reason: .invalidAcknowledgement
                ))
            }
            if case let .armed(preemptRevision) = outcome {
                await installAcceptedArm(request, preemptRevision: preemptRevision)
            }
            await lane.release()
            return outcome
        } catch {
            await lane.release()
            throw error
        }
    }

    private func installAcceptedSteer(
        _ receipt: GenerationSteerReceipt,
        normalizedText: String,
        handle: GenerationHandle
    ) async {
        guard var snapshot = latestSnapshots[handle],
              !snapshot.state.isTerminal else { return }
        if case .stopping = snapshot.state { return }

        let receiptIDs = Set([receipt.steerID, receipt.clientSteerID])
        let wasApplied = snapshot.appliedSteers.contains { applied in
            !receiptIDs.isDisjoint(with: Set([applied.id, applied.clientSteerID].compactMap { $0 }))
        }
        let isRecoverable = snapshot.recoverableSteers.contains { pending in
            !receiptIDs.isDisjoint(with: Set([pending.id, pending.clientSteerID].compactMap { $0 }))
        }
        guard !wasApplied, !isRecoverable else { return }

        let incoming = PendingSteer(
            id: receipt.steerID,
            clientSteerID: receipt.clientSteerID,
            text: normalizedText,
            files: [],
            preempt: receipt.preempt,
            preemptRevision: receipt.preemptRevision
        )
        if let index = snapshot.pendingSteers.firstIndex(where: { pending in
            pending.id == receipt.steerID || pending.clientSteerID == receipt.clientSteerID
        }) {
            let existing = snapshot.pendingSteers[index]
            // A partial identity may be promoted, but conflicting proof never
            // overwrites a different queued item.
            guard (existing.id == receipt.steerID || existing.clientSteerID == receipt.clientSteerID),
                  existing.clientSteerID.map({ $0 == receipt.clientSteerID }) ?? true else {
                return
            }
            if let existingRevision = existing.preemptRevision,
               receipt.preemptRevision.map({ $0 < existingRevision }) ?? true {
                var preserved = incoming
                preserved.preempt = existing.preempt
                preserved.preemptRevision = existingRevision
                snapshot.pendingSteers[index] = preserved
            } else {
                snapshot.pendingSteers[index] = incoming
            }
        } else {
            snapshot.pendingSteers.append(incoming)
        }
        await installSteeringSnapshot(snapshot)
    }

    private func removeAcceptedCancelledSteer(_ request: GenerationSteerControlRequest) async {
        guard var snapshot = latestSnapshots[request.handle],
              !snapshot.state.isTerminal else { return }
        snapshot.pendingSteers.removeAll { pending in
            pending.id == request.steerID
                && (pending.clientSteerID == nil || pending.clientSteerID == request.clientSteerID)
        }
        await installSteeringSnapshot(snapshot)
    }

    private func installReceiptLeftover(
        _ receipt: GenerationSteerReceipt,
        normalizedText: String,
        handle: GenerationHandle
    ) async {
        guard var snapshot = latestSnapshots[handle] else { return }
        let receiptIDs = Set([receipt.steerID, receipt.clientSteerID])
        let wasApplied = snapshot.appliedSteers.contains { applied in
            !receiptIDs.isDisjoint(with: Set([applied.id, applied.clientSteerID].compactMap { $0 }))
        }
        snapshot.pendingSteers.removeAll { pending in
            !receiptIDs.isDisjoint(with: Set([pending.id, pending.clientSteerID].compactMap { $0 }))
        }
        if !wasApplied,
           !snapshot.recoverableSteers.contains(where: { pending in
               !receiptIDs.isDisjoint(with: Set([pending.id, pending.clientSteerID].compactMap { $0 }))
           }) {
            snapshot.recoverableSteers.append(PendingSteer(
                id: receipt.steerID,
                clientSteerID: receipt.clientSteerID,
                text: normalizedText,
                files: [],
                preempt: receipt.preempt,
                preemptRevision: receipt.preemptRevision
            ))
        }
        // The replay receipt proves this exact epoch is settled but does not
        // disclose whether its terminal cause was completion, abort, or
        // failure. `superseded` is the fail-closed terminal state: it prevents
        // active recovery without inventing a clean-completion outcome.
        if !snapshot.state.isTerminal { snapshot.state = .superseded }
        snapshot.pendingInteraction = nil
        activeStreamTasks[handle]?.cancel()
        activeStreamTasks[handle] = nil
        await installSteeringSnapshot(snapshot)
    }

    private func installAcceptedArm(
        _ request: GenerationSteerControlRequest,
        preemptRevision: Int
    ) async {
        guard var snapshot = latestSnapshots[request.handle],
              !snapshot.state.isTerminal,
              let index = snapshot.pendingSteers.firstIndex(where: { pending in
                  pending.id == request.steerID
                      && (pending.clientSteerID == nil || pending.clientSteerID == request.clientSteerID)
              }) else { return }
        let currentRevision = snapshot.pendingSteers[index].preemptRevision ?? -1
        guard preemptRevision >= currentRevision else { return }
        snapshot.pendingSteers[index].clientSteerID = request.clientSteerID
        snapshot.pendingSteers[index].preempt = true
        snapshot.pendingSteers[index].preemptRevision = preemptRevision
        await installSteeringSnapshot(snapshot)
    }

    private func installSteeringSnapshot(_ snapshot: GenerationSnapshot) async {
        var snapshot = snapshot
        snapshot.updatedAt = Date()
        latestSnapshots[snapshot.handle] = snapshot
        await generationSession.install(snapshot)
        do {
            try await persist(snapshot)
        } catch {
            // A proven server acknowledgement remains authoritative even if
            // its local recovery checkpoint cannot be written immediately.
            AppLog.persistence.error("Generation steer checkpoint failed after authoritative acknowledgement.")
        }
    }
}
