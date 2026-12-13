import DesignKit
import Foundation
import LibreChatDomain
import LibreChatProtocol

extension ChatModel {
    var canGuideCurrentResponse: Bool {
        guard state == .loaded,
              isStreaming,
              !isStopping,
              steeringOperation == nil,
              uncertainSteering == nil,
              let handle = activeGeneration,
              owns(handle),
              handle.protocolVersion == 2,
              handle.generationCreatedAt.map({ $0 >= 0 }) == true,
              let snapshot = generationSnapshot,
              snapshot.handle == handle,
              !snapshot.state.isTerminal,
              snapshot.pendingInteraction == nil else { return false }
        if case .stopping = snapshot.state { return false }
        return true
    }

    var steeringStatusMessage: String? {
        guard uncertainSteering?.handle == activeGeneration else { return nil }
        return "Syncing your direction…"
    }

    func generationSteerSelection() -> GenerationSteerSelection? {
        guard canGuideCurrentResponse, let handle = activeGeneration else { return nil }
        return GenerationSteerSelection(
            handle: handle,
            clientSteerID: UUID().uuidString
        )
    }

    func submitSteer(
        _ selection: GenerationSteerSelection,
        text: String,
        preempt: Bool
    ) async throws -> GenerationSteerSubmissionOutcome {
        let draftState = GenerationSteerDraftState(draft: text)
        guard draftState.canSubmit else {
            throw GenerationSteeringPresentationError.invalidText
        }
        guard canGuideCurrentResponse,
              activeGeneration == selection.handle,
              generationSnapshot?.handle == selection.handle,
              owns(selection.handle) else {
            throw GenerationSteeringPresentationError.generationChanged
        }

        let operation = SteeringOperationKey(
            id: UUID(),
            handle: selection.handle,
            kind: .submit(clientSteerID: selection.clientSteerID)
        )
        steeringOperation = operation
        defer {
            if steeringOperation == operation { steeringOperation = nil }
        }

        do {
            let outcome = try await repository.submitSteer(GenerationSteerRequest(
                profileID: profileID,
                accountID: accountID,
                conversationID: conversation.id,
                handle: selection.handle,
                clientSteerID: selection.clientSteerID,
                text: draftState.normalizedText,
                preempt: preempt
            ))
            guard isCurrentSteeringOperation(operation) else {
                throw GenerationSteeringPresentationError.staleAcknowledgement
            }

            switch outcome {
            case let .queued(receipt), let .replayed(receipt):
                uncertainSteering = nil
                installAcceptedSteer(
                    receipt,
                    text: draftState.normalizedText,
                    handle: selection.handle
                )
                if preempt, !receipt.preempt {
                    errorMessage = "Direction queued for the next normal response boundary. Apply sooner is unavailable for this run."
                }
            case .settled:
                uncertainSteering = nil
                await reconcileSteeringState(handle: selection.handle)
            case let .leftover(receipt):
                uncertainSteering = nil
                installRecoverableSteer(
                    receipt,
                    text: draftState.normalizedText,
                    handle: selection.handle
                )
                errorMessage = "The response ended before this direction was applied. It was saved for explicit recovery."
                await reconcileSteeringState(handle: selection.handle)
            case let .deliveryUncertain(uncertainty):
                uncertainSteering = UncertainSteeringKey(
                    handle: selection.handle,
                    clientSteerID: uncertainty.clientSteerID,
                    steerID: uncertainty.steerID
                )
                errorMessage = "Direction delivery could not be verified. It will not be sent again until LibreChat reports its status."
                await reconcileSteeringState(handle: selection.handle)
            }
            return outcome
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            if error.isUnauthorized { await onUnauthorized() }
            throw GenerationSteeringPresentationError.from(error)
        }
    }

    func cancelPendingSteer(_ steer: PendingSteer) {
        guard let request = steeringControlRequest(for: steer),
              steeringOperation == nil else { return }
        let operation = SteeringOperationKey(
            id: UUID(),
            handle: request.handle,
            kind: .cancel(steerID: request.steerID, clientSteerID: request.clientSteerID)
        )
        steeringOperation = operation
        Task { [weak self] in
            guard let self else { return }
            defer {
                if steeringOperation == operation { steeringOperation = nil }
            }
            do {
                let outcome = try await repository.cancelSteer(request)
                guard isCurrentSteeringOperation(operation) else { return }
                switch outcome {
                case .removed:
                    removeAcceptedSteer(steer, handle: request.handle)
                case .notRemoved:
                    errorMessage = "This direction could not be removed. Refreshing its current server state."
                    await reconcileSteeringState(handle: request.handle)
                case let .deliveryUncertain(uncertainty):
                    uncertainSteering = UncertainSteeringKey(
                        handle: request.handle,
                        clientSteerID: uncertainty.clientSteerID,
                        steerID: uncertainty.steerID
                    )
                    errorMessage = "Removal could not be verified. The action will not be repeated automatically."
                    await reconcileSteeringState(handle: request.handle)
                }
            } catch is CancellationError {
                return
            } catch {
                guard isCurrentSteeringOperation(operation) else { return }
                errorMessage = GenerationSteeringPresentationError.from(error).localizedDescription
                if error.isUnauthorized { await onUnauthorized() }
            }
        }
    }

    func armPendingSteer(_ steer: PendingSteer) {
        guard let request = steeringControlRequest(for: steer),
              steeringOperation == nil else { return }
        let operation = SteeringOperationKey(
            id: UUID(),
            handle: request.handle,
            kind: .arm(steerID: request.steerID, clientSteerID: request.clientSteerID)
        )
        steeringOperation = operation
        Task { [weak self] in
            guard let self else { return }
            defer {
                if steeringOperation == operation { steeringOperation = nil }
            }
            do {
                let outcome = try await repository.armSteer(request)
                guard isCurrentSteeringOperation(operation) else { return }
                switch outcome {
                case let .armed(preemptRevision):
                    armAcceptedSteer(steer, revision: preemptRevision, handle: request.handle)
                case .notArmed:
                    errorMessage = "Apply sooner is unavailable. The direction remains queued for a normal boundary."
                    await reconcileSteeringState(handle: request.handle)
                case let .deliveryUncertain(uncertainty):
                    uncertainSteering = UncertainSteeringKey(
                        handle: request.handle,
                        clientSteerID: uncertainty.clientSteerID,
                        steerID: uncertainty.steerID
                    )
                    errorMessage = "Apply-sooner delivery could not be verified. The action will not be repeated automatically."
                    await reconcileSteeringState(handle: request.handle)
                }
            } catch is CancellationError {
                return
            } catch {
                guard isCurrentSteeringOperation(operation) else { return }
                errorMessage = GenerationSteeringPresentationError.from(error).localizedDescription
                if error.isUnauthorized { await onUnauthorized() }
            }
        }
    }

    func canQueueRecoverableSteer(
        _ steer: PendingSteer,
        from batch: RecoverableSteerBatch
    ) -> Bool {
        guard canGenerateRemotely(),
              !conversation.isTemporaryConversation,
              followUpOperation == nil,
              uploads.isEmpty,
              routingState == .authoritative,
              historyState == .authoritative,
              batch.handle.profileID == profileID,
              batch.handle.accountID == accountID,
              batch.handle.conversationID == conversation.id,
              steer.clientSteerID != nil,
              steer.files.isEmpty,
              !steer.text.isEmpty,
              steer.text == steer.text.trimmingCharacters(in: .whitespacesAndNewlines),
              steer.text.utf16.count <= 16_000,
              recoverableCompletionSignal(for: batch.handle) != nil else { return false }
        return batch.steers.contains { $0.recoveryIdentity == steer.recoveryIdentity }
    }

    func queueRecoverableSteer(
        _ steer: PendingSteer,
        from batch: RecoverableSteerBatch
    ) {
        guard canQueueRecoverableSteer(steer, from: batch),
              let signal = recoverableCompletionSignal(for: batch.handle),
              let sourceUserID = generationSnapshot?.response?.parentMessageID,
              let target = conversation.target else { return }
        let identity = steer.recoveryIdentity
        let operation = FollowUpOperationKey(
            id: UUID(),
            profileID: profileID,
            accountID: accountID,
            conversationID: conversation.id,
            kind: .enqueueRecovery(handle: batch.handle, identity: identity)
        )
        followUpOperation = operation
        Task { [weak self] in
            guard let self else { return }
            defer {
                if followUpOperation == operation { followUpOperation = nil }
            }
            do {
                let current = try await repository.followUpQueue(
                    conversationID: operation.conversationID
                )
                let namespace = try FollowUpQueueNamespace(
                    profileID: profileID,
                    accountID: accountID,
                    conversationID: conversation.id
                )
                let recovery = try FollowUpRecoverableSource(
                    handle: batch.handle,
                    identity: identity
                )
                let item = try FollowUpQueueItem(
                    id: FollowUpQueueItemID(),
                    namespace: namespace,
                    order: try Self.nextFollowUpOrder(after: current),
                    text: steer.text,
                    target: FollowUpTargetFingerprint(target: target),
                    sourceAnchor: FollowUpSourceAnchor(
                        handle: batch.handle,
                        sourceUserMessageID: sourceUserID
                    ),
                    recoverableSource: recovery
                )
                let updated = try await repository.enqueueFollowUp(item)
                try Task.checkCancellation()
                guard isCurrentFollowUpOperation(operation) else { return }
                followUpQueue = updated
                await continueWithFollowUpQueue(after: signal, operationID: nil)
            } catch is CancellationError {
                return
            } catch {
                guard isCurrentFollowUpOperation(operation) else { return }
                errorMessage = "The saved direction was not queued. \(error.userFacingMessage)"
                if error.isUnauthorized { await onUnauthorized() }
            }
        }
    }

    func discardRecoverableSteer(
        _ steer: PendingSteer,
        from batch: RecoverableSteerBatch
    ) {
        let identity = steer.recoveryIdentity
        guard followUpOperation == nil,
              batch.handle.profileID == profileID,
              batch.handle.accountID == accountID,
              batch.handle.conversationID == conversation.id,
              steer.clientSteerID != nil,
              batch.steers.contains(where: { $0.recoveryIdentity == identity }) else { return }
        let operation = FollowUpOperationKey(
            id: UUID(),
            profileID: profileID,
            accountID: accountID,
            conversationID: conversation.id,
            kind: .discardRecovery(handle: batch.handle, identity: identity)
        )
        followUpOperation = operation
        Task { [weak self] in
            guard let self else { return }
            defer {
                if followUpOperation == operation { followUpOperation = nil }
            }
            do {
                let outcome = try await repository.discardRecoverableSteer(
                    RecoverableSteerDiscardRequest(
                        profileID: profileID,
                        accountID: accountID,
                        conversationID: conversation.id,
                        sourceHandle: batch.handle,
                        identity: identity
                    )
                )
                guard isCurrentFollowUpOperation(operation) else { return }
                switch outcome {
                case .discarded:
                    await refreshFollowUpState()
                    errorMessage = nil
                case .notRemoved:
                    await refreshFollowUpState()
                    errorMessage = "LibreChat did not confirm removal. The saved direction remains available."
                case .conflict:
                    await refreshFollowUpState()
                    errorMessage = "This saved direction changed on the server. Review the refreshed recovery state."
                case .unauthorized:
                    await onUnauthorized()
                case .deliveryUncertain:
                    errorMessage = "Removal could not be verified. It will not be repeated automatically."
                }
            } catch is CancellationError {
                return
            } catch {
                guard isCurrentFollowUpOperation(operation) else { return }
                errorMessage = "The saved direction was not removed. \(error.userFacingMessage)"
                if error.isUnauthorized { await onUnauthorized() }
            }
        }
    }

    private func steeringControlRequest(
        for steer: PendingSteer
    ) -> GenerationSteerControlRequest? {
        guard steeringOperation == nil,
              uncertainSteering == nil,
              let handle = activeGeneration,
              owns(handle),
              generationSnapshot?.handle == handle,
              generationSnapshot?.pendingSteers.contains(where: {
                  $0.id == steer.id && $0.clientSteerID == steer.clientSteerID
              }) == true,
              let clientSteerID = steer.clientSteerID,
              !clientSteerID.isEmpty else { return nil }
        return GenerationSteerControlRequest(
            profileID: profileID,
            accountID: accountID,
            conversationID: conversation.id,
            handle: handle,
            steerID: steer.id,
            clientSteerID: clientSteerID
        )
    }

    private func isCurrentSteeringOperation(_ operation: SteeringOperationKey) -> Bool {
        steeringOperation == operation
            && activeGeneration == operation.handle
            && generationSnapshot?.handle == operation.handle
            && owns(operation.handle)
    }

    private func installAcceptedSteer(
        _ receipt: GenerationSteerReceipt,
        text: String,
        handle: GenerationHandle
    ) {
        guard var snapshot = generationSnapshot,
              snapshot.handle == handle,
              !snapshot.state.isTerminal else { return }
        let identities = Set([receipt.steerID, receipt.clientSteerID])
        guard !snapshot.appliedSteers.contains(where: {
            !identities.isDisjoint(with: Set([$0.id, $0.clientSteerID].compactMap { $0 }))
        }), !snapshot.recoverableSteers.contains(where: {
            !identities.isDisjoint(with: Set([$0.id, $0.clientSteerID].compactMap { $0 }))
        }) else { return }

        let pending = PendingSteer(
            id: receipt.steerID,
            clientSteerID: receipt.clientSteerID,
            text: text,
            preempt: receipt.preempt,
            preemptRevision: receipt.preemptRevision
        )
        snapshot.pendingSteers.removeAll {
            $0.id == receipt.steerID || $0.clientSteerID == receipt.clientSteerID
        }
        let insertionIndex = min(max(receipt.position, 0), snapshot.pendingSteers.count)
        snapshot.pendingSteers.insert(pending, at: insertionIndex)
        generationSnapshot = snapshot
    }

    private func installRecoverableSteer(
        _ receipt: GenerationSteerReceipt,
        text: String,
        handle: GenerationHandle
    ) {
        guard var snapshot = generationSnapshot,
              snapshot.handle == handle else { return }
        snapshot.pendingSteers.removeAll {
            $0.id == receipt.steerID || $0.clientSteerID == receipt.clientSteerID
        }
        snapshot.recoverableSteers.removeAll {
            $0.id == receipt.steerID || $0.clientSteerID == receipt.clientSteerID
        }
        snapshot.recoverableSteers.append(PendingSteer(
            id: receipt.steerID,
            clientSteerID: receipt.clientSteerID,
            text: text,
            preempt: receipt.preempt,
            preemptRevision: receipt.preemptRevision
        ))
        generationSnapshot = snapshot
    }

    private func removeAcceptedSteer(_ steer: PendingSteer, handle: GenerationHandle) {
        guard var snapshot = generationSnapshot, snapshot.handle == handle else { return }
        snapshot.pendingSteers.removeAll {
            $0.id == steer.id && $0.clientSteerID == steer.clientSteerID
        }
        generationSnapshot = snapshot
    }

    private func armAcceptedSteer(
        _ steer: PendingSteer,
        revision: Int,
        handle: GenerationHandle
    ) {
        guard var snapshot = generationSnapshot,
              snapshot.handle == handle,
              let index = snapshot.pendingSteers.firstIndex(where: {
                  $0.id == steer.id && $0.clientSteerID == steer.clientSteerID
              }) else { return }
        let currentRevision = snapshot.pendingSteers[index].preemptRevision ?? -1
        guard revision >= currentRevision else { return }
        snapshot.pendingSteers[index].preempt = true
        snapshot.pendingSteers[index].preemptRevision = revision
        generationSnapshot = snapshot
    }

    private func reconcileSteeringState(handle: GenerationHandle) async {
        do {
            let reconciled = try await repository.reconcile(handle)
            guard activeGeneration == handle, owns(handle) else { return }
            apply(reconciled)
            if reconciled.state.isTerminal, let operationID = activeOperationID {
                let followUpSignal = followUpSignal(from: reconciled)
                await reloadAfterGeneration()
                guard activeGeneration == handle, activeOperationID == operationID else { return }
                if let followUpSignal,
                   await continueWithFollowUpQueue(
                       after: followUpSignal,
                       operationID: operationID
                   ) {
                    return
                }
                finishOperation(operationID)
            }
        } catch {
            guard activeGeneration == handle, owns(handle) else { return }
            if error.isUnauthorized { await onUnauthorized() }
        }
    }
}
