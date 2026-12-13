import Foundation
import LibreChatDomain
import LibreChatProtocol
import OSLog

extension AppModel {
    func startGenerationRecovery(
        repository: LibreChatRepository,
        profileID: ServerProfileID?,
        accountID: AccountID?,
        publishToVisibleChat: Bool = false,
        trigger: GenerationRecoveryTrigger = .foreground
    ) {
        guard let profileID, let accountID else { return }
        generationRecoveryTask?.cancel()
        let taskID = UUID()
        let selectionEpoch = profileSelectionEpoch
        generationRecoveryTaskID = taskID
        generationRecoveryTask = Task { [weak self] in
            do {
                guard let self else { return }
                let queueRecovery = try await self.reconcileFollowUpAdmissions(
                    repository: repository,
                    profileID: profileID,
                    accountID: accountID,
                    selectionEpoch: selectionEpoch
                )
                try Task.checkCancellation()
                let snapshots = try await repository.recoverActiveGenerations()
                try Task.checkCancellation()
                guard self.generationRecoveryTaskID == taskID,
                      self.profileSelectionEpoch == selectionEpoch,
                      self.selectedServer?.id == profileID,
                      self.selectedServer?.accountIdentifier == accountID else { return }
                if publishToVisibleChat {
                    if self.generationRecoverySequence < .max {
                        self.generationRecoverySequence += 1
                        self.generationRecoverySignal = GenerationRecoverySignal(
                            sequence: self.generationRecoverySequence,
                            profileID: profileID,
                            accountID: accountID,
                            activeSnapshots: snapshots,
                            trigger: trigger
                        )
                    }
                }
                AppLog.generation.info(
                    "Generation recovery completed; recoverableCount=\(snapshots.count, privacy: .public), queueJournalCount=\(queueRecovery.journalCount, privacy: .public), queueReconciledCount=\(queueRecovery.reconciledCount, privacy: .public)."
                )
                self.finishGenerationRecovery(taskID: taskID)
            } catch is CancellationError {
                self?.finishGenerationRecovery(taskID: taskID)
                return
            } catch LibreChatProtocolError.unauthorized {
                guard let self,
                      self.generationRecoveryTaskID == taskID,
                      self.profileSelectionEpoch == selectionEpoch,
                      self.selectedServer?.id == profileID,
                      self.selectedServer?.accountIdentifier == accountID else { return }
                self.finishGenerationRecovery(taskID: taskID)
                await self.expireSession()
            } catch {
                guard let self, self.generationRecoveryTaskID == taskID else { return }
                self.finishGenerationRecovery(taskID: taskID)
                AppLog.generation.error("Server generation discovery failed; local checkpoints remain available.")
            }
        }
    }

    private func reconcileFollowUpAdmissions(
        repository: LibreChatRepository,
        profileID: ServerProfileID,
        accountID: AccountID,
        selectionEpoch: Int
    ) async throws -> (journalCount: Int, reconciledCount: Int) {
        let namespaces: [FollowUpQueueNamespace]
        do {
            namespaces = try await dependencies.cache.followUpQueueNamespaces(
                profileID: profileID,
                accountID: accountID
            )
        } catch {
            // A malformed queue journal is never treated as empty or removed.
            // Ordinary generation recovery may continue, but automatic queue
            // actions remain disabled until that cache state is repaired.
            AppLog.persistence.error(
                "Follow-up queue discovery failed closed; automatic queue reconciliation was skipped."
            )
            return (0, 0)
        }

        var reconciledCount = 0
        for namespace in namespaces {
            try Task.checkCancellation()
            guard profileSelectionEpoch == selectionEpoch,
                  selectedServer?.id == profileID,
                  selectedServer?.accountIdentifier == accountID else {
                throw CancellationError()
            }
            let coordinator = FollowUpQueueDrainCoordinator(
                cache: dependencies.cache,
                repository: repository,
                namespace: namespace
            )
            do {
                switch try await coordinator.reconcileOutstandingAdmission() {
                case .admitted, .committed, .deliveredWithoutEpoch, .delivered:
                    reconciledCount += 1
                case .noWork, .deliveryUncertain, .blocked, .ambiguous:
                    break
                }
            } catch FollowUpDrainError.unauthorized {
                throw LibreChatProtocolError.unauthorized
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                // Transport-unavailable or individually corrupt journals stay
                // locked under their exact attempt and cannot block recovery
                // for another conversation in the same account.
                continue
            }
        }
        return (namespaces.count, reconciledCount)
    }

    func cancelGenerationRecovery() {
        generationRecoveryTask?.cancel()
        generationRecoveryTask = nil
        generationRecoveryTaskID = nil
    }

    private func finishGenerationRecovery(taskID: UUID) {
        guard generationRecoveryTaskID == taskID else { return }
        generationRecoveryTask = nil
        generationRecoveryTaskID = nil
    }

    func receiveConnectivityPath(reachable: Bool) {
        guard connectivityRecoveryGate.receivesPath(reachable: reachable),
              isApplicationActive,
              phase == .signedIn else { return }

        // A session restored as authenticatedOffline must revalidate on the
        // connectivity edge itself: the network can return while the app stays
        // foregrounded, and without this the session remains read-only until
        // the next background/foreground cycle.
        if case .authenticatedOffline = authenticationState {
            AppLog.generation.info("Network connectivity returned; revalidating the offline session.")
            Task { await retryOfflineSession() }
            return
        }

        guard !isOffline,
              let repository = activeRuntime?.repository,
              let profileID = selectedServer?.id,
              let accountID = selectedServer?.accountIdentifier else { return }

        AppLog.generation.info("Network connectivity returned; starting generation reconciliation.")
        Task { await uploadManager?.applicationBecameActive() }
        startGenerationRecovery(
            repository: repository,
            profileID: profileID,
            accountID: accountID,
            publishToVisibleChat: true,
            trigger: .connectivity
        )
    }
}
