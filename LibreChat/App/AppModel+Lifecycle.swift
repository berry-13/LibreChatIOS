import Foundation
import LocalAuthentication
import LibreChatDomain
import LibreChatProtocol
import OSLog
import UIKit

/// Each transition owns its own identifier so a late expiration cannot
/// end the next transition's checkpoint.
@MainActor
final class StreamCheckpointTime {
    private var identifier: UIBackgroundTaskIdentifier = .invalid
    private let end: (UIBackgroundTaskIdentifier) -> Void

    init(
        begin: (@escaping @MainActor @Sendable () -> Void) -> UIBackgroundTaskIdentifier = { expire in
            UIApplication.shared.beginBackgroundTask(withName: "Save active replies", expirationHandler: expire)
        },
        end: @escaping (UIBackgroundTaskIdentifier) -> Void = { UIApplication.shared.endBackgroundTask($0) }
    ) {
        self.end = end
        identifier = begin { [weak self] in self?.finish() }
    }

    func finish() {
        guard identifier != .invalid else { return }
        let current = identifier
        identifier = .invalid
        end(current)
    }
}

extension AppModel {
    func sceneBecameActive() {
        activeSceneCount += 1
        guard activeSceneCount == 1 else { return }
        lifecycleGeneration &+= 1
        let generation = lifecycleGeneration
        Task { await applicationBecameActive(lifecycleGeneration: generation) }
    }

    func sceneResignedActive() {
        activeSceneCount = max(0, activeSceneCount - 1)
        // Snapshot masking for a resigning scene is scene-local (driven by
        // that scene's own scenePhase in AppRootView), so a still-active
        // sibling window keeps working; the global lock below engages only
        // when the LAST active scene resigns.
        guard activeSceneCount == 0 else { return }
        // At once: a return before the task below has run must not skip it.
        engageAppLock()
        lifecycleGeneration &+= 1
        let generation = lifecycleGeneration
        Task { await applicationBecameInactive(lifecycleGeneration: generation) }
    }

    func applicationBecameInactive(lifecycleGeneration generation: Int? = nil) async {
        // A stale inactive callback (superseded by a newer transition) must
        // not flip the app inactive or cancel the foreground recovery.
        guard generation == nil || generation == lifecycleGeneration else { return }
        isApplicationActive = false
        // The lock engages synchronously, before the first suspension point:
        // iOS can capture the app-switcher snapshot as soon as the scene
        // resigns active, and stream teardown below can await persistence
        // work with conversations still on screen.
        engageAppLock()
        AppLog.generation.info("Application became inactive; checkpointing and detaching generation streams.")
        cancelGenerationRecovery()
        generationRecoverySignal = nil
        // Persist the existing account-scoped generation snapshots before
        // dropping SSE. Expiration releases the assertion without aborting
        // the server job or resubmitting its prompt.
        let time = phase == .signedIn ? StreamCheckpointTime() : nil
        defer { time?.finish() }
        // The validating closure is checked at the repository's
        // post-checkpoint cancellation boundary, after the await that could
        // have been superseded by a foreground recovery.
        await activeRuntime?.repository.detachActiveStreams(
            validating: { [weak self] in generation == nil || self?.lifecycleGeneration == generation }
        )
        if let generation, generation != lifecycleGeneration { return }
        // Checkpointing can have (re)created SQLite sidecars; re-apply their
        // backup exclusion while inactive/background, the state in which
        // iCloud backups actually run.
        AppDependencies.excludePrivateDataFromBackups(
            storeURL: AppDependencies.defaultCacheStoreURL
        )
    }

    func applicationBecameActive(lifecycleGeneration generation: Int? = nil) async {
        // A stale active callback (superseded by a later resignation) must
        // not mark the app active or restart work.
        guard generation == nil || generation == lifecycleGeneration else { return }
        isApplicationActive = true
        // A session restored as authenticatedOffline can reconnect while the
        // app is closed: revalidate its bearer on the next foreground.
        if case .authenticatedOffline = authenticationState {
            Task { await retryOfflineSession() }
            return
        }
        // SQLite can recreate -wal/-shm sidecars after the one-shot
        // exclusion; re-apply it on every activation so replacements never
        // stay backup-eligible.
        AppDependencies.excludePrivateDataFromBackups(storeURL: AppDependencies.defaultCacheStoreURL)
        guard phase == .signedIn, !isOffline,
              let activatingRuntime = activeRuntime,
              let activatingProfileID = selectedServer?.id,
              let activatingAccountID = selectedServer?.accountIdentifier else { return }
        let selectionEpoch = profileSelectionEpoch
        await uploadManager?.applicationBecameActive()
        // A profile/account switch across this suspension owns the fresh
        // recovery; the stale activation must not restart work for it.
        guard selectionEpoch == profileSelectionEpoch,
              selectedServer?.id == activatingProfileID,
              selectedServer?.accountIdentifier == activatingAccountID else { return }
        AppLog.generation.info("Application became active; starting generation reconciliation.")
        startGenerationRecovery(
            repository: activatingRuntime.repository,
            profileID: activatingProfileID,
            accountID: activatingAccountID,
            publishToVisibleChat: true
        )
    }

    /// Whatever is on screen: a session can be restored, or another saved server
    /// opened, by the time of the return.
    private func engageAppLock() {
        guard appLock.isEnabled else { return }
        isAppLocked = true
        unlockProblem = nil
        // Face ID itself takes the app out of the front for a moment.
        if !isUnlocking { asksToUnlock = true }
    }

    /// What keeps the lock from being turned on, or nil once it is as asked.
    func setAppLockEnabled(_ enabled: Bool) async -> String? {
        // Enabling without a usable device-authentication policy would brick
        // the app behind an unlock that can never succeed.
        if enabled, await appLock.canUnlock() == false {
            return "This device has no passcode. Set one in the Settings app under Face ID & Passcode or Touch ID & Passcode, then turn on the lock here."
        }
        appLock.isEnabled = enabled
        if !enabled { isAppLocked = false }
        return nil
    }

    /// Once by itself for each time the app was left. After that only the
    /// button asks, or cancelling would ask again without an end.
    func askToUnlock() async {
        guard isAppLocked, asksToUnlock else { return }
        asksToUnlock = false
        await unlockApp()
    }

    func unlockApp() async {
        guard !isUnlocking else { return }
        isUnlocking = true
        defer { isUnlocking = false }
        unlockProblem = nil
        do {
            if try await appLock.unlock() { isAppLocked = false }
        } catch {
            // Interrupted by a call or by leaving the app, not by the person.
            if (error as? LAError)?.code == .systemCancel { asksToUnlock = true }
            unlockProblem = Self.unlockProblem(for: error)
        }
    }

    static func unlockProblem(for error: Error) -> String? {
        switch (error as? LAError)?.code {
        case .userCancel, .appCancel, .systemCancel:
            nil
        case .passcodeNotSet:
            "This device has no passcode anymore. Set one in the Settings app, then come back and unlock LibreChat."
        default:
            "That did not work. Tap Unlock to try again."
        }
    }
}
