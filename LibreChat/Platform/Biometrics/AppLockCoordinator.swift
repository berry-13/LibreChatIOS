import Foundation
import LocalAuthentication

@MainActor
final class AppLockCoordinator {
    private static let enabledKey = "librechat.local-app-lock"

    var isEnabled: Bool {
        get { UserDefaults.standard.bool(forKey: Self.enabledKey) }
        set { UserDefaults.standard.set(newValue, forKey: Self.enabledKey) }
    }

    #if DEBUG
    /// `PREVIEW_FACEID`: what Face ID answers in turn, "yes" or "no" and "yes"
    /// after the last one, "none" for a phone without a passcode, "real" for
    /// the one of the simulator.
    private static let previewAnswers = (ProcessInfo.processInfo.environment["PREVIEW_FACEID"] ?? "yes")
        .split(separator: ",").map(String.init)
    private var asked = 0

    private func previewAnswer() async throws -> Bool {
        let answer = asked < Self.previewAnswers.count ? Self.previewAnswers[asked] : "yes"
        asked += 1
        try await Task.sleep(for: .seconds(0.8))
        guard answer == "yes" else { throw LAError(.userCancel) }
        return true
    }
    #endif

    /// Whether the device can currently evaluate the authentication policy.
    /// Without a passcode (and without an available biometric fallback) an
    /// enabled lock can never be satisfied.
    func canUnlock() async -> Bool {
        #if DEBUG
        if UIPreviewServer.current != nil, Self.previewAnswers.first != "real" { return Self.previewAnswers.first != "none" }
        #endif
        let context = LAContext()
        var error: NSError?
        return context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error)
    }

    func unlock() async throws -> Bool {
        #if DEBUG
        if UIPreviewServer.current != nil, Self.previewAnswers.first != "real" { return try await previewAnswer() }
        #endif
        let context = LAContext()
        context.localizedCancelTitle = "Cancel"
        var error: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else {
            throw error ?? LAError(.biometryNotAvailable)
        }
        return try await context.evaluatePolicy(
            .deviceOwnerAuthentication,
            localizedReason: "Unlock your cached LibreChat conversations."
        )
    }
}
