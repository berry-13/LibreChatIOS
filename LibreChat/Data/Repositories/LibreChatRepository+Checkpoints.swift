import Foundation
import LibreChatDomain
import LibreChatProtocol
import OSLog

extension LibreChatRepository {
    func checkpointActiveGenerations() async {
        var candidateCount = 0
        var savedCount = 0
        for snapshot in latestSnapshots.values where !snapshot.state.isTerminal
            && !temporaryConversationIDs.contains(snapshot.handle.conversationID) {
            candidateCount += 1
            do {
                try await cache.save(snapshot)
                savedCount += 1
            } catch {
                AppLog.persistence.error("Generation checkpoint failed while detaching active streams.")
            }
        }
        AppLog.generation.info(
            "Generation checkpoint pass completed; candidateCount=\(candidateCount, privacy: .public), savedCount=\(savedCount, privacy: .public)."
        )
    }

    /// Before the credentials go: whatever still waits must not leave with
    /// those of the next person.
    func endSession() async {
        isSignedOut = true
        await detachActiveStreams()
    }

    func detachActiveStreams(validating: (@MainActor @Sendable () -> Bool)? = nil) async {
        fileTransferEpoch &+= 1
        let activeStreamCount = activeStreamTasks.count
        await checkpointActiveGenerations()
        // The checkpoint is the suspension point: a lifecycle transition
        // that foregrounded the app during it owns the fresh recovery, so
        // the destructive cancellation must not run.
        if let validating, !(await validating()) {
            AppLog.generation.info("Stream detach superseded by a newer lifecycle; streams kept.")
            return
        }
        activeStreamTasks.values.forEach { $0.cancel() }
        activeStreamTasks.removeAll()
        AppLog.generation.info(
            "Generation streams detached; streamCount=\(activeStreamCount, privacy: .public)."
        )
    }

    func resetInMemoryState() {
        fileTransferEpoch &+= 1
        activeStreamTasks.values.forEach { $0.cancel() }
        activeStreamTasks.removeAll()
        initialResume.removeAll()
        lastCheckpoint.removeAll()
        latestSnapshots.removeAll()
        steeringControlLanes.removeAll()
        conversationSynchronizationIDs = nil
        nextConversationSynchronizationCursor = nil
        temporaryConversationIDs.removeAll()
        promptMutationID = nil
        presetMutationID = nil
        basicAgentCreationID = nil
        agentMutationIDs.removeAll()
        skillActivationMutationID = nil
    }

    func checkpoint(_ snapshot: GenerationSnapshot, force: Bool) async {
        let prior = lastCheckpoint[snapshot.handle] ?? .distantPast
        guard force || snapshot.updatedAt.timeIntervalSince(prior) >= 2 else { return }
        do {
            try await persist(snapshot)
            if snapshot.state.isTerminal {
                lastCheckpoint[snapshot.handle] = nil
            } else {
                lastCheckpoint[snapshot.handle] = snapshot.updatedAt
            }
        } catch {
            AppLog.persistence.error("Generation checkpoint failed.")
        }
    }

    func persist(_ snapshot: GenerationSnapshot) async throws {
        guard !temporaryConversationIDs.contains(snapshot.handle.conversationID) else {
            lastCheckpoint[snapshot.handle] = nil
            return
        }
        if snapshot.state.isTerminal {
            if snapshot.recoverableSteers.isEmpty {
                try await cache.remove(handle: snapshot.handle)
            } else {
                try await cache.save(snapshot)
            }
            lastCheckpoint[snapshot.handle] = nil
        } else {
            try await cache.save(snapshot)
        }
    }

    func record(_ snapshot: GenerationSnapshot) {
        latestSnapshots[snapshot.handle] = snapshot
        if snapshot.state.isTerminal { activeStreamTasks[snapshot.handle] = nil }
    }

    func register(task: Task<Void, Never>, for handle: GenerationHandle) {
        activeStreamTasks[handle]?.cancel()
        activeStreamTasks[handle] = task
    }

    static func requiresImmediateCheckpoint(_ state: GenerationState) -> Bool {
        switch state {
        case .awaitingApproval, .stopping, .reconciling, .superseded, .completed, .aborted, .failed: true
        default: false
        }
    }
}
