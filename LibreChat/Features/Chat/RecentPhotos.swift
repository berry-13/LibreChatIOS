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
        background { HoldArea(isEnabled: isEnabled, action: action).accessibilityHidden(true) }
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
        guard bounds.contains(touch.location(in: self)), let touched = touch.view else { return false }
        // Something larger can lie above the control, such as the chat list.
        return bounds.insetBy(dx: -12, dy: -12).contains(touched.convert(touched.bounds, to: self))
    }

    func gestureRecognizer(
        _ recognizer: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer
    ) -> Bool { true }
}
