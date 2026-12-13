import Foundation
import LibreChatDomain
import LibreChatProtocol
import OSLog

extension AppModel {
    /// Re-runs selection for the currently selected profile after an
    /// authenticatedOffline state, so a reconnected network restores the
    /// full session instead of leaving the app read-only.
    func retryOfflineSession() async {
        guard let profile = selectedServer else { return }
        await select(profile: profile)
    }

    func clearCache() async {
        guard cacheHealth.allowsUserInitiatedClear else {
            notice = cacheRepairNotice
            return
        }
        guard let selectedServer else { return }
        guard let purgeRuntime = activeRuntime else { return }
        let purgeProfile = selectedServer
        let purgeUploadManager = uploadManager
        let selectionEpoch = profileSelectionEpoch
        cancelGenerationRecovery()
        generationRecoverySignal = nil
        await purgeRuntime.repository.detachActiveStreams()
        // Drain the manager before the purge deletes its namespace: a
        // cancelled performUpload would otherwise recreate rows after the
        // purge, and in-flight requests could continue through it.
        await purgeUploadManager?.resetAfterCachePurge()
        let originatingAccountID = purgeProfile.accountIdentifier
        do {
            try await dependencies.cache.purge(
                profileID: purgeProfile.id,
                accountID: purgeProfile.accountIdentifier
            )
            // Only the originating profile's namespace was purged; a scene
            // that switched profiles mid-purge must keep its own uploads and
            // in-memory state untouched. Account replacement on the same
            // profile does not advance the epoch, hence the explicit check.
            guard selectionEpoch == profileSelectionEpoch,
                  self.selectedServer?.accountIdentifier == originatingAccountID else { return }
            // The purged namespace's repository must drop its retained
            // snapshots, cursors, and generation-session state too.
            await purgeRuntime.repository.resetInMemoryState()
            cacheEpoch = UUID()
            notice = "Saved cache cleared. LibreChat will reload this server's current data."
            if !isOffline, let repository = activeRuntime?.repository {
                startGenerationRecovery(
                    repository: repository,
                    profileID: selectedServer.id,
                    accountID: selectedServer.accountIdentifier
                )
            }
        } catch {
            notice = "The saved cache could not be cleared completely."
            AppLog.persistence.error("Cache purge failed.")
        }
    }

    /// Called synchronously from the scene-phase callback so the lock screen
    /// replaces the signed-in content before iOS can snapshot the scene.
    func discardUploadsForConversation(_ conversationID: ConversationID) async {
        await uploadManager?.discardUploads(for: conversationID)
    }
}
