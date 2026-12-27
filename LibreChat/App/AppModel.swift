import Foundation
import LibreChatDomain
import LibreChatProtocol
import Network
import Observation

@MainActor
@Observable
final class AppModel {
    enum Phase: Equatable {
        case restoring
        case needsServer
        case signedOut
        case signedIn
    }

    static let legacyServerKey = "librechat.server-url"

    let dependencies: AppDependencies

    /// True when running against deterministic in-process UI test fixtures.
    var uiTestFixtureIsActive: Bool {
        #if DEBUG
        dependencies.uiTestFixture != nil
        #else
        false
        #endif
    }
    var phase: Phase = .restoring
    var profiles: [ServerProfile] = []
    var selectedServer: ServerProfile?
    var authenticationState: AuthenticationState = .restoring
    var compatibility: CompatibilityResult?
    var isWorking = false
    var isRefreshingServerPolicy = false
    var pendingAccountReplacement: AuthenticatedSession?
    var pendingTerms: PublicTermsOfService?
    var cacheEpoch = UUID()
    var generationRecoverySignal: GenerationRecoverySignal?
    var notice: String?

    var activeRuntime: ProfileRuntime?
    var uploadManager: UploadManager?
    var didAttemptRestore = false
    var profileSelectionEpoch = 0
    let mobileAuthentication = MobileAuthenticationCoordinator()
    let appLock = AppLockCoordinator()
    /// Stays on while nobody is signed in, because another saved server can be
    /// opened from there. Unlocking or signing in ends it.
    var isAppLocked = false
    /// Asked for by itself as soon as the app is in front.
    var asksToUnlock = true
    var isUnlocking = false
    /// Why the last try to unlock did not work, shown on the lock screen.
    var unlockProblem: String?
    var generationRecoveryTask: Task<Void, Never>?
    var generationRecoveryTaskID: UUID?
    var generationRecoverySequence: UInt64 = 0
    private let connectivityMonitor: NWPathMonitor
    private let connectivityMonitorQueue = DispatchQueue(
        label: "com.librechat.connectivity-recovery",
        qos: .utility
    )
    var connectivityRecoveryGate = ConnectivityRecoveryGate()
    var isApplicationActive = true

    init(dependencies: AppDependencies) {
        self.dependencies = dependencies
        let monitor = NWPathMonitor()
        connectivityMonitor = monitor
        monitor.pathUpdateHandler = { [weak self] path in
            // Keep `NWPath` on the monitor queue. Its reachability bit is the
            // only information needed by the main-actor recovery coordinator.
            let reachable = path.status == .satisfied
            Task { @MainActor [weak self] in
                self?.receiveConnectivityPath(reachable: reachable)
            }
        }
        monitor.start(queue: connectivityMonitorQueue)
    }

    deinit {
        connectivityMonitor.cancel()
    }

    var isSigningIn = false

    /// The app enables multiple scenes: generation streams and the lock are
    /// global, so teardown engages only when the LAST active scene resigns.
    var activeSceneCount = 0
    /// Advances on every scene transition so a stale inactive teardown can
    /// never cancel streams that a foreground recovery just registered.
    var lifecycleGeneration = 0

    /// Avatar mutations advance this so a profile GET that captured the old
    /// avatar can never overwrite the freshly reconciled account.
    var accountStateRevision = 0
}
