import Foundation
import LibreChatDomain
import LibreChatProtocol
import OSLog

extension AppModel {
    func restoreIfNeeded() async {
        guard !didAttemptRestore else { return }
        didAttemptRestore = true
        // A cold launch never passes through applicationBecameInactive. Locked
        // before the session is there, so that nothing of it shows first.
        isAppLocked = appLock.isEnabled
        #if DEBUG
        if let fixture = dependencies.uiTestFixture {
            await installUITestFixture(fixture)
            return
        }
        #endif
        do {
            profiles = try await dependencies.cache.profiles()
            try await migrateLegacyServerIfNeeded()
        } catch {
            AppLog.persistence.error("Profile restoration failed.")
        }

        guard let profile = profiles.first else {
            authenticationState = .needsServer
            phase = .needsServer
            return
        }
        await select(profile: profile, restoring: true)
    }

    #if DEBUG
    private func installUITestFixture(_ fixture: UITestFixture) async {
        if ProcessInfo.processInfo.environment["PREVIEW_STATE"] == "first-start" {
            authenticationState = .needsServer
            phase = .needsServer
            return
        }
        let runtime = dependencies.profileRuntime(for: fixture.profile)
        activeRuntime = runtime
        selectedServer = fixture.profile
        profiles = [fixture.profile]
        await runtime.protocolRuntime.authSession.setAuthenticated(fixture.session)
        do {
            try await accept(session: fixture.session, runtime: runtime, replacingAccount: false)
            if ProcessInfo.processInfo.arguments.contains("-offline-fixture") {
                authenticationState = .authenticatedOffline(fixture.session.user)
            }
        } catch {
            authenticationState = .signedOut(fixture.profile.id)
            phase = .signedOut
            notice = "UI test fixtures could not start."
        }
    }
    #endif

    func connect(to input: String) async throws {
        isWorking = true
        notice = nil
        profileSelectionEpoch &+= 1
        let selectionEpoch = profileSelectionEpoch
        defer {
            // This connection owns the busy flag; a superseded run releases it.
            if selectionEpoch == profileSelectionEpoch { isWorking = false }
        }

        let address = try ServerAddress.parse(input)
        var profile = ServerProfile(
            baseURL: address.url,
            displayName: address.displayName,
            trustPolicy: address.url.scheme == "http" ? .localDevelopment : .system
        )
        let runtime = dependencies.profileRuntime(for: profile)
        try await runtime.repository.healthCheck()
        guard selectionEpoch == profileSelectionEpoch else { return }
        let compatibility = try await runtime.repository.discoverCapabilities()
        guard selectionEpoch == profileSelectionEpoch else { return }
        profile.capabilities = compatibility.capabilities
        try await dependencies.cache.save(profile: profile, selected: true)
        // The save itself suspends; ownership must be revalidated before the
        // shared selection state is committed.
        guard selectionEpoch == profileSelectionEpoch else { return }

        profiles.removeAll { $0.id == profile.id }
        profiles.insert(profile, at: 0)
        activeRuntime = runtime
        selectedServer = profile
        generationRecoverySignal = nil
        self.compatibility = compatibility
        authenticationState = .signedOut(profile.id)
        phase = .signedOut
    }

    func select(profile: ServerProfile, restoring: Bool = false) async {
        profileSelectionEpoch &+= 1
        let selectionEpoch = profileSelectionEpoch
        // Every session transition flushes session-scoped image caches so one
        // account's avatars, icons, and file previews can never render in
        // another account's session.
        ServerEntityImageStore.removeAllCachedImages()
        FileImagePreviewStore.removeAllCachedImages()
        let selectionUploadManager = uploadManager
        let outgoingRuntime = activeRuntime
        cancelGenerationRecovery()
        generationRecoverySignal = nil
        isWorking = true
        notice = nil
        authenticationState = .restoring
        phase = .restoring
        await selectionUploadManager?.resetAfterCachePurge()
        // The reset drains cancelled tasks and suspends; a concurrent scene
        // selection owns the shared manager after it resumes. This stale
        // selection owns the busy flag, so abandoning it must release that
        // too (the defer intentionally skips it).
        guard selectionEpoch == profileSelectionEpoch else {
            isWorking = false
            return
        }
        uploadManager = nil
        pendingAccountReplacement = nil
        pendingTerms = nil
        defer {
            if selectionEpoch == profileSelectionEpoch {
                isWorking = false
            }
        }

        // Stream cleanup belongs to the runtime this selection replaced.
        if let outgoingRepository = outgoingRuntime?.repository {
            await outgoingRepository.detachActiveStreams()
        }
        guard selectionEpoch == profileSelectionEpoch else { return }

        let runtime = dependencies.profileRuntime(for: profile)
        activeRuntime = runtime
        selectedServer = profile
        try? await dependencies.cache.save(profile: profile, selected: true)
        guard selectionEpoch == profileSelectionEpoch else { return }

        do {
            let discovered = try await runtime.repository.discoverCapabilities()
            guard selectionEpoch == profileSelectionEpoch else { return }
            compatibility = discovered
            updateSelectedCapabilities(discovered.capabilities)
        } catch {
            guard selectionEpoch == profileSelectionEpoch else { return }
            compatibility = profile.capabilities.map {
                CompatibilityResult(supported: true, warnings: [], capabilities: $0)
            }
        }

        do {
            let session = try await runtime.protocolRuntime.authSession.restoreSession()
            guard selectionEpoch == profileSelectionEpoch else { return }
            try await accept(
                session: session,
                runtime: runtime,
                replacingAccount: false,
                selectionEpoch: selectionEpoch
            )
        } catch is CancellationError {
            return
        } catch let required as TwoFactorEnrollmentRequired {
            guard selectionEpoch == profileSelectionEpoch else { return }
            authenticationState = .awaitingTwoFactor(required.challenge)
            phase = .signedOut
        } catch let error as LibreChatProtocolError {
            guard selectionEpoch == profileSelectionEpoch else { return }
            // Server-controlled payloads ride inside protocol errors; only a
            // finite category reaches the persistent OS log.
            AppLog.authentication.error(
                "Session restore failed: \(Self.sessionRestoreFailureLabel(error))"
            )
            switch error {
            case .transport:
                if let cached = try? await dependencies.cache.lastVerifiedAccount(
                    profileID: profile.id,
                    accountID: profile.accountIdentifier
                ) {
                    guard selectionEpoch == profileSelectionEpoch else { return }
                    let resolvedCached = Self.accountWithResolvedAvatar(
                        cached,
                        baseURL: profile.baseURL
                    )
                    await runtime.repository.activate(account: resolvedCached)
                    guard selectionEpoch == profileSelectionEpoch else { return }
                    authenticationState = .authenticatedOffline(resolvedCached)
                    phase = .signedIn
                    notice = "You are offline. Saved chats can be read; changes need a connection."
                } else {
                    authenticationState = .signedOut(profile.id)
                    phase = .signedOut
                    notice = "The server is saved, but it could not be reached."
                }
            default:
                await invalidateSession(
                    for: profile,
                    runtime: runtime,
                    selectionEpoch: selectionEpoch
                )
            }
        } catch {
            guard selectionEpoch == profileSelectionEpoch else { return }
            AppLog.authentication.error(
                "Session restore failed unexpectedly: \(String(describing: error), privacy: .public)"
            )
            authenticationState = .signedOut(profile.id)
            phase = .signedOut
            notice = "The server is saved, but the previous session could not be restored."
        }
    }

    func chooseAnotherServer() async {
        // This transition changes the shared selection; the epoch fence must
        // advance so an in-flight sign-out for the removed profile cannot
        // overwrite the fresh .needsServer state afterwards.
        profileSelectionEpoch &+= 1
        let transitionEpoch = profileSelectionEpoch
        let outgoingRuntime = activeRuntime
        let outgoingUploadManager = uploadManager
        cancelGenerationRecovery()
        generationRecoverySignal = nil
        await outgoingRuntime?.repository.detachActiveStreams()
        // Ownership must be revalidated after every suspension and before
        // each global assignment: a superseded transition must never clear
        // the newly selected session's runtime or manager.
        guard transitionEpoch == profileSelectionEpoch else { return }
        activeRuntime = nil
        await outgoingUploadManager?.resetAfterCachePurge()
        guard transitionEpoch == profileSelectionEpoch else { return }
        uploadManager = nil
        selectedServer = nil
        authenticationState = .needsServer
        compatibility = nil
        pendingAccountReplacement = nil
        pendingTerms = nil
        notice = nil
        phase = .needsServer
    }

    func removeProfile(_ profile: ServerProfile) async {
        let runtime = selectedServer?.id == profile.id
            ? activeRuntime
            : dependencies.profileRuntime(for: profile)
        if let runtime {
            await runtime.repository.endSession()
            try? await runtime.protocolRuntime.authSession.clearAuthentication(clearCookies: true)
        }
        if selectedServer?.id == profile.id { await chooseAnotherServer() }
        do {
            try await dependencies.cache.remove(profileID: profile.id)
            profiles.removeAll { $0.id == profile.id }
            // The removed profile's unsent canvases and staged attachments
            // live outside the SwiftData namespace, but they may only be
            // deleted once the authoritative cache removal succeeded: on
            // failure the retained profile must keep its unsent user work.
            UnsentCanvasManifestStore.removeAllForProfile(profile.id)
            UploadManager.removeStagingDirectoryForProfile(profileID: profile.id)
        } catch {
            notice = "The server profile could not be removed completely."
            AppLog.persistence.error("Server profile purge failed.")
        }
    }

    func replaceProfile(_ profile: ServerProfile) {
        if let index = profiles.firstIndex(where: { $0.id == profile.id }) {
            profiles[index] = profile
        } else {
            profiles.insert(profile, at: 0)
        }
    }

    private func migrateLegacyServerIfNeeded() async throws {
        guard profiles.isEmpty,
              let saved = UserDefaults.standard.string(forKey: Self.legacyServerKey),
              let address = try? ServerAddress.parse(saved) else { return }
        let profile = ServerProfile(
            baseURL: address.url,
            displayName: address.displayName,
            trustPolicy: address.url.scheme == "http" ? .localDevelopment : .system
        )
        try await dependencies.cache.save(profile: profile, selected: true)
        profiles = [profile]
        UserDefaults.standard.removeObject(forKey: Self.legacyServerKey)
    }
}
