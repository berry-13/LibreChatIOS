import PhotosUI
import SwiftUI
import UIKit

/// The newest photos in one row, for the picture taken a moment ago. The system
/// draws them outside the app: no permission is needed, and the app gets only
/// the one that is tapped.
struct RecentPhotos: View {
    let pick: (PhotosPickerItem) -> Void
    let showAll: () -> Void
    @State private var picked: PhotosPickerItem?

    var body: some View {
        VStack(spacing: 0) {
            PhotosPicker("Recent photos", selection: $picked, matching: .images)
                .photosPickerStyle(.compact)
                .photosPickerDisabledCapabilities([.search, .collectionNavigation, .stagingArea, .selectionActions])
                .photosPickerAccessoryVisibility(.hidden, edges: .all)
                .frame(height: 132)
                .accessibilityIdentifier("recent-photos")
            Button(action: showAll) {
                Label("All photos", systemImage: "photo.on.rectangle")
                    .font(.body.weight(.medium))
                    .frame(maxWidth: .infinity, minHeight: 50)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("all-photos")
        }
        .frame(width: 340)
        .onChange(of: picked) { _, item in
            if let item { pick(item) }
        }
    }
}

extension View {
    /// Holding this control does something else than tapping it. A menu opens
    /// as soon as a finger rests on it, so it has to wait until the finger is
    /// up again or has stayed.
    func onHold(isEnabled: Bool, perform action: @escaping @MainActor () -> Void) -> some View {
        modifier(HoldTrial(isEnabled: isEnabled, action: action))
    }
}

private struct HoldArea: UIViewRepresentable {
    let isEnabled: Bool
    let action: @MainActor () -> Void

    func makeUIView(context: Context) -> HoldAreaView { HoldAreaView() }

    func updateUIView(_ view: HoldAreaView, context: Context) {
        view.hold.isEnabled = isEnabled
        view.action = action
    }

    static func dismantleUIView(_ view: HoldAreaView, coordinator: ()) {
        view.hold.view?.removeGestureRecognizer(view.hold)
    }
}

/// Only marks the area: the control lies above it and gets the touches, so the
/// recognizer listens on the window.
private final class HoldAreaView: UIView, UIGestureRecognizerDelegate {
    let hold = UILongPressGestureRecognizer()
    var action: (@MainActor () -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        hold.minimumPressDuration = 0.35
        hold.delaysTouchesBegan = HoldTrial.way != "b"
        hold.delegate = self
        hold.addTarget(self, action: #selector(held))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        hold.view?.removeGestureRecognizer(hold)
        window?.addGestureRecognizer(hold)
    }

    @objc private func held() {
        guard hold.state == .began else { return }
        action?()
    }

    func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        guard let shown = window, bounds.contains(touch.location(in: self)) else { return false }
        // Something else can lie above the button, such as an open sheet.
        return touch.view.map { $0.window === shown } ?? false
    }

    func gestureRecognizer(
        _ recognizer: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer
    ) -> Bool { true }
}

/// Preview only: several ways to tell a hold from a tap on a menu.
private struct HoldTrial: ViewModifier {
    static let way = ProcessInfo.processInfo.environment["PREVIEW_HOLD"] ?? "a"
    let isEnabled: Bool
    let action: @MainActor () -> Void

    func body(content: Content) -> some View {
        switch Self.way {
        case "c": content.highPriorityGesture(LongPressGesture(minimumDuration: 0.35).onEnded { _ in action() })
        case "d": content.simultaneousGesture(LongPressGesture(minimumDuration: 0.35).onEnded { _ in action() })
        case "e":
            content.overlay {
                Color.clear.contentShape(Rectangle())
                    .onTapGesture { MenuFinder.open() }
                    .onLongPressGesture(minimumDuration: 0.35) { action() }
            }
        case "f": content
        default: content.background { HoldArea(isEnabled: isEnabled, action: action).accessibilityHidden(true) }
        }
    }
}

@MainActor private enum MenuFinder {
    static func open() {
        let windows = UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.windows }.joined()
        var buttons: [UIButton] = []
        func visit(_ view: UIView) {
            if let button = view as? UIButton, button.menu != nil { buttons.append(button) }
            view.subviews.forEach(visit)
        }
        windows.forEach(visit)
        // The plus is the menu lowest on the screen.
        let plus = buttons.max { $0.convert($0.bounds, to: nil).midY < $1.convert($1.bounds, to: nil).midY }
        if #available(iOS 17.4, *) { plus?.performPrimaryAction() }
    }
}
