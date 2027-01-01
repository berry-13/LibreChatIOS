import SwiftUI
import UIKit

/// The lock screen in a window of its own. Sheets, alerts, menus, pictures and
/// the keyboard stand in front of the app's own views and take a moment to
/// leave with them, so only a window in front of all of them covers everything,
/// also in the picture the app switcher takes.
struct LockCover: UIViewRepresentable {
    let model: AppModel
    let isShown: Bool

    let activity: LiveSceneActivity

    func makeUIView(context: Context) -> LockCoverAnchor {
        let anchor = LockCoverAnchor(model: model)
        activity.windowAnchor = anchor
        return anchor
    }

    func updateUIView(_ anchor: LockCoverAnchor, context: Context) { anchor.isShown = isShown }

    static func dismantleUIView(_ anchor: LockCoverAnchor, coordinator: Void) { anchor.isShown = false }
}

/// Stands in the app's window to know which one of several has to be covered.
final class LockCoverAnchor: UIView {
    private let model: AppModel
    private var cover: UIWindow?

    var isShown = false {
        didSet { if isShown != oldValue { update() } }
    }

    init(model: AppModel) {
        self.model = model
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        isAccessibilityElement = false
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Not used") }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        update()
    }

    private func update() {
        // VoiceOver could still reach what stays below, also an open sheet.
        window?.accessibilityElementsHidden = isShown
        guard isShown else {
            guard let cover else { return }
            self.cover = nil
            cover.isHidden = true
            window?.makeKey()
            return
        }
        guard cover == nil, let scene = window?.windowScene else { return }
        let cover = UIWindow(windowScene: scene)
        // In front of alerts and of the keyboard.
        cover.windowLevel = UIWindow.Level(rawValue: 100_000_000)
        cover.rootViewController = UIHostingController(rootView: ZStack {
            AppBackground()
            AppLockView(appModel: model)
        })
        cover.accessibilityViewIsModal = true
        self.cover = cover
        // The key window has the keyboard, so it leaves the one below.
        cover.makeKeyAndVisible()
    }
}

extension View {
    /// For secrets that wait on the screen while someone fetches a code from
    /// another app. iOS keeps the picture of the app switcher on the disk.
    func hiddenWhileAway() -> some View { modifier(HiddenWhileAway()) }
}

private struct HiddenWhileAway: ViewModifier {
    @Environment(\.scenePhase) private var scenePhase

    func body(content: Content) -> some View {
        content
            .opacity(scenePhase == .active ? 1 : 0)
            .animation(nil, value: scenePhase)
    }
}
