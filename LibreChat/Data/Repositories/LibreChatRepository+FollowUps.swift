import Foundation
import LibreChatDomain
import LibreChatProtocol
import OSLog

extension LibreChatRepository {
    func recoverableGenerations() async throws -> [GenerationSnapshot] {
        try await cache.recoverableGenerations(profileID: profile.id, accountID: activeAccountID())
            .filter { !temporaryConversationIDs.contains($0.handle.conversationID) }
    }

    func followUpQueue(
        conversationID: ConversationID
    ) async throws -> FollowUpQueueSnapshot {
        try rejectTemporaryDurableQueue(conversationID)
        return try await cache.followUpQueue(
            namespace: followUpNamespace(conversationID: conversationID)
        )
    }

    func enqueueFollowUp(_ item: FollowUpQueueItem) async throws -> FollowUpQueueSnapshot {
        try rejectTemporaryDurableQueue(item.namespace.conversationID)
        let namespace = try followUpNamespace(conversationID: item.namespace.conversationID)
        guard item.namespace == namespace else { throw FollowUpQueueError.contextMismatch }
        return try await cache.mutateFollowUpQueue(namespace: namespace) { reducer in
            try reducer.enqueue(item)
        }.snapshot
    }

    func editQueuedFollowUp(
        itemID: FollowUpQueueItemID,
        conversationID: ConversationID,
        text: String
    ) async throws -> FollowUpQueueSnapshot {
        let namespace = try followUpNamespace(conversationID: conversationID)
        return try await cache.mutateFollowUpQueue(namespace: namespace) { reducer in
            try reducer.editQueued(itemID: itemID, text: text)
        }.snapshot
    }

    func removeQueuedFollowUp(
        itemID: FollowUpQueueItemID,
        conversationID: ConversationID
    ) async throws -> FollowUpQueueSnapshot {
        let namespace = try followUpNamespace(conversationID: conversationID)
        return try await cache.mutateFollowUpQueue(namespace: namespace) { reducer in
            try reducer.removeQueued(itemID: itemID)
        }.snapshot
    }

    func drainFollowUp(
        after signal: FollowUpGenerationSignal
    ) async throws -> FollowUpDrainResult {
        try rejectTemporaryDurableQueue(signal.handle.conversationID)
        let namespace = try followUpNamespace(conversationID: signal.handle.conversationID)
        return try await FollowUpQueueDrainCoordinator(
            cache: cache,
            repository: self,
            namespace: namespace
        ).drain(after: signal)
    }

    func recoverableSteerBatches(
        conversationID: ConversationID
    ) async throws -> [RecoverableSteerBatch] {
        try rejectTemporaryDurableQueue(conversationID)
        return try await cache.terminalSteerRecoveries(
            profileID: profile.id,
            accountID: activeAccountID(),
            conversationID: conversationID
        )
    }

    func acknowledgeRecoverableSteers(
        handle: GenerationHandle,
        identities: Set<RecoverableSteerIdentity>
    ) async throws -> RecoverableSteerBatch? {
        let accountID = try activeAccountID()
        guard handle.profileID == profile.id, handle.accountID == accountID else {
            throw RecoverableSteerError.contextMismatch
        }
        let remaining = try await cache.acknowledgeTerminalSteers(
            profileID: profile.id,
            accountID: accountID,
            conversationID: handle.conversationID,
            handle: handle,
            identities: identities
        )
        if var snapshot = latestSnapshots[handle] {
            snapshot.recoverableSteers = remaining?.steers ?? []
            snapshot.updatedAt = remaining?.checkpointedAt ?? Date()
            latestSnapshots[handle] = snapshot
            await generationSession.install(snapshot)
        }
        return remaining
    }

    func discardRecoverableSteer(
        _ request: RecoverableSteerDiscardRequest
    ) async throws -> RecoverableSteerDiscardOutcome {
        let clientSteerID = try await validateRecoverableSteerDiscard(request)
        let lane = steeringLane(for: request.sourceHandle)
        await lane.acquire()
        do {
            try Task.checkCancellation()
            // The recovery may have been acknowledged while this operation
            // waited for the exact-generation control lane.
            _ = try await validateRecoverableSteerDiscard(request)
            let apiRequest = try LibreChatSteeringAPI.discardRecoverable(
                conversationID: request.conversationID,
                generationCreatedAt: try steeringEpoch(for: request.sourceHandle),
                identity: request.identity
            )
            let response: HTTPResponse
            do {
                response = try await executeSteeringRequest(apiRequest)
            } catch is CancellationError {
                await lane.release()
                return .deliveryUncertain(SteeringDeliveryUncertainty(
                    clientSteerID: clientSteerID,
                    steerID: request.identity.id,
                    reason: .transport
                ))
            } catch let error as LibreChatProtocolError {
                if let outcome = Self.recoverableDiscardOutcome(
                    for: error,
                    clientSteerID: clientSteerID,
                    steerID: request.identity.id
                ) {
                    await lane.release()
                    return outcome
                }
                throw error
            }

            let outcome: RecoverableSteerDiscardOutcome
            do {
                outcome = try JSONDecoder()
                    .decode(GenerationSteerCancelResponseDTO.self, from: response.data)
                    .recoverableDiscardOutcome(
                        statusCode: response.statusCode,
                        identity: request.identity,
                        expectedProtocolVersion: Self.generationProtocolVersion
                    )
            } catch {
                await lane.release()
                return .deliveryUncertain(SteeringDeliveryUncertainty(
                    clientSteerID: clientSteerID,
                    steerID: request.identity.id,
                    reason: .invalidAcknowledgement
                ))
            }

            if case .discarded = outcome {
                do {
                    _ = try await acknowledgeRecoverableSteers(
                        handle: request.sourceHandle,
                        identities: Set([request.identity])
                    )
                } catch {
                    // The server proof is final. Preserve the exact identity
                    // in the outcome so a local acknowledgement can be
                    // repaired without repeating the cancel mutation.
                    AppLog.persistence.error(
                        "Terminal steer local acknowledgement failed after confirmed server discard."
                    )
                }
            }
            await lane.release()
            return outcome
        } catch {
            await lane.release()
            throw error
        }
    }

    /// Returns an admission proof only when the retained v2 status snapshot
    /// names the exact queued user row and frozen text/parent coordinates.
    /// Jobless status and merely same-conversation activity are deliberately
    /// insufficient: another client may own a newer generation epoch.
    func followUpAdmissionProof(
        for attempt: FollowUpAdmissionAttempt
    ) async throws -> FollowUpAdmissionProof? {
        let fingerprint = attempt.fingerprint
        let namespace = fingerprint.namespace
        guard namespace.profileID == profile.id,
              namespace.accountID == (try activeAccountID()),
              fingerprint.sourceAnchor.handle.protocolVersion == Self.generationProtocolVersion,
              let predecessorEpoch = fingerprint.sourceAnchor.handle.generationCreatedAt else {
            throw LibreChatProtocolError.unsupported(
                "This waiting message belongs to another account. Switch to that account to send it."
            )
        }
        let status = try await generationStatus(
            conversationID: namespace.conversationID,
            protocolVersion: Self.generationProtocolVersion
        )
        guard status.generationProtocolVersion == Self.generationProtocolVersion,
              let streamID = status.streamID,
              streamID == namespace.conversationID.rawValue,
              let createdAt = status.createdAt,
              createdAt >= 0,
              createdAt > predecessorEpoch,
              let resume = status.resumeState?.objectValue,
              let user = resume["userMessage"]?.objectValue,
              user["messageId"]?.stringValue == attempt.clientMessageID.rawValue,
              user["conversationId"]?.stringValue == namespace.conversationID.rawValue,
              user["parentMessageId"]?.stringValue == fingerprint.parentMessageID.rawValue,
              user["text"]?.stringValue == fingerprint.text,
              Self.hasExactFollowUpFiles(
                  user["files"],
                  expectedIDs: fingerprint.attachments.map { $0.file.id }
              ),
              Self.isAbsentOrEmptyArray(user["quotes"]),
              Self.isAbsentOrEmptyArray(user["manualSkills"]),
              Self.isAbsentOrEmptyArray(user["alwaysAppliedSkills"]),
              let rawResponseMessageID = resume["responseMessageId"]?.stringValue,
              !rawResponseMessageID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return nil
        }
        let responseMessageID = MessageID(rawValue: rawResponseMessageID)
        guard Self.isPersistedFollowUpMessageID(responseMessageID),
              responseMessageID != attempt.clientMessageID,
              responseMessageID != fingerprint.parentMessageID else {
            return nil
        }
        let handle = GenerationHandle(
            profileID: namespace.profileID,
            accountID: namespace.accountID,
            clientRequestID: attempt.clientRequestID,
            streamID: streamID,
            conversationID: namespace.conversationID,
            generationCreatedAt: createdAt,
            protocolVersion: Self.generationProtocolVersion
        )

        if status.active {
            guard status.status == "running" || status.status == "requires_action" else {
                return nil
            }
            // Install the exact caller-owned handle before app-wide active-job
            // discovery runs. Otherwise `/active` can recover the same epoch
            // under a synthetic client request ID and the visible chat cannot
            // prove ownership of the original queued admission.
            _ = try await reconcile(handle, with: status)
            return .active(handle)
        }
        switch status.status {
        case "complete":
            return .terminal(
                handle: handle,
                terminal: .completed(responseMessageID: responseMessageID)
            )
        case "aborted":
            return .terminal(handle: handle, terminal: .aborted)
        case "error":
            return .terminal(handle: handle, terminal: .failed)
        default:
            return nil
        }
    }

    private static func isAbsentOrEmptyArray(_ value: JSONValue?) -> Bool {
        guard let value else { return true }
        return value.arrayValue?.isEmpty == true
    }

    private static func hasExactFollowUpFiles(
        _ value: JSONValue?,
        expectedIDs: [String]
    ) -> Bool {
        guard Set(expectedIDs).count == expectedIDs.count else { return false }
        guard let value else { return expectedIDs.isEmpty }
        guard let files = value.arrayValue else { return false }
        let observedIDs = files.compactMap { file -> String? in
            guard let object = file.objectValue,
                  let id = object["file_id"]?.stringValue,
                  !id.isEmpty else { return nil }
            return id
        }
        return observedIDs.count == files.count
            && Set(observedIDs).count == observedIDs.count
            && Set(observedIDs) == Set(expectedIDs)
    }

    private static func isPersistedFollowUpMessageID(_ id: MessageID) -> Bool {
        let value = id.rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty,
              value != "new",
              !value.hasPrefix("local-"),
              value != "NO_PARENT",
              value != "00000000-0000-0000-0000-000000000000" else {
            return false
        }
        return !value.unicodeScalars.contains(where: { $0.value == 0 })
    }
}
