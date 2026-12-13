import Foundation
import LibreChatDomain
import LibreChatProtocol
import Network

/// Reduces noisy `NWPathMonitor` callbacks to an offline-to-online edge.
///
/// The first observation is deliberately ignored: a launch-time reachable
/// path is not a connectivity return and foreground reconciliation owns that
/// recovery path.
struct ConnectivityRecoveryGate: Sendable {
    private(set) var lastReachable: Bool?

    mutating func receivesPath(reachable: Bool) -> Bool {
        defer { lastReachable = reachable }
        return lastReachable == false && reachable
    }
}
