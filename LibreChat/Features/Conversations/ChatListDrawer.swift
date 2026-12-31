import SwiftUI
import UIKit

/// The chat list on a phone. It slides in over the chat from the leading edge,
/// under the finger or from the list button, and leaves a strip of the chat in
/// sight to go back to.
struct ChatListDrawer<Drawer: View>: ViewModifier {
    @Binding var isOpen: Bool
    let onClosed: () -> Void
    @ViewBuilder let drawer: () -> Drawer

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.layoutDirection) private var layoutDirection
    @Environment(\.displayScale) private var displayScale
    @Environment(\.sceneActivity) private var sceneActivity
    /// 0 is closed, 1 is open.
    @State private var openness: CGFloat = 0
    @State private var isMounted = false

    func body(content: Content) -> some View {
        content
            .accessibilityHidden(isMounted)
            .environment(\.followChatListSwipe, isMounted ? nil : follow)
            .overlay {
                if isMounted {
                    GeometryReader { geometry in panel(width: Self.width(in: geometry.size.width)) }
                }
            }
            .onChange(of: isOpen) { _, isOpen in
                dismissKeyboard()
                if isMounted {
                    settle()
                } else if isOpen {
                    // Settles once it is on screen, so it has a place to slide from.
                    isMounted = true
                }
            }
    }

    private func panel(width: CGFloat) -> some View {
        ZStack(alignment: .leading) {
            Color.black.opacity(0.35 * openness)
                .ignoresSafeArea()
                .contentShape(Rectangle())
                .onTapGesture { isOpen = false }
                .gesture(closingDrag(width: width))
                .accessibilityHidden(true)
            drawer()
                .frame(width: width)
                .background(Color(uiColor: .systemBackground).ignoresSafeArea())
                // The dimmed chat is as black as the list in dark mode.
                .overlay(alignment: .trailing) {
                    Color(uiColor: .separator).frame(width: 1 / displayScale).ignoresSafeArea()
                }
                .offset(x: (openness - 1) * width * (layoutDirection == .rightToLeft ? -1 : 1))
                .accessibilityAddTraits(.isModal)
                .accessibilityAction(.escape) { isOpen = false }
        }
        .onAppear { if isOpen { settle() } }
    }

    private func closingDrag(width: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 8)
            .onChanged { drag in openness = Self.clamp(1 + towardsOpen(drag.translation.width) / width) }
            .onEnded { drag in
                isOpen = towardsOpen(drag.predictedEndTranslation.width) > -width / 2
                settle()
            }
    }

    private func follow(_ phase: ChatListSwipePhase) {
        switch phase {
        case .began:
            dismissKeyboard()
            isMounted = true
        case let .moved(distance, width):
            openness = Self.clamp(distance / Self.width(in: width))
        case let .ended(predicted, width):
            isOpen = predicted > Self.width(in: width) / 2
            settle()
        }
    }

    private func settle() {
        withAnimation(reduceMotion ? nil : .snappy(duration: 0.3)) {
            openness = isOpen ? 1 : 0
        } completion: {
            if isOpen, openness == 1 {
                if sceneActivity.isActive {
                    UIAccessibility.post(notification: .screenChanged, argument: nil)
                }
                return
            }
            guard !isOpen, openness == 0, isMounted else { return }
            isMounted = false
            onClosed()
            if sceneActivity.isActive {
                UIAccessibility.post(notification: .screenChanged, argument: nil)
            }
        }
    }

    private func towardsOpen(_ distance: CGFloat) -> CGFloat {
        layoutDirection == .rightToLeft ? -distance : distance
    }

    private func dismissKeyboard() {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }

    private static func width(in total: CGFloat) -> CGFloat { max(min(total - 48, 420), 1) }
    private static func clamp(_ value: CGFloat) -> CGFloat { min(max(value, 0), 1) }
}

enum ChatListSwipePhase {
    case began
    case moved(CGFloat, width: CGFloat)
    case ended(predicted: CGFloat, width: CGFloat)
}

private extension EnvironmentValues {
    /// Set by the drawer while a swipe can open it.
    @Entry var followChatListSwipe: (@MainActor (ChatListSwipePhase) -> Void)?
}

extension View {
    /// A swipe from the leading edge of this page opens the chat list. Pages
    /// opened on top of it keep the system's swipe back.
    func opensChatListFromEdge() -> some View { modifier(ChatListEdge()) }
}

private struct ChatListEdge: ViewModifier {
    @Environment(\.followChatListSwipe) private var follow

    func body(content: Content) -> some View {
        content.background { LeadingEdgeSwipe(onChange: follow) }
    }
}

/// The system's own edge swipe, so scrolling and buttons near the edge keep
/// working. It listens on the page behind it and not on what is above.
private struct LeadingEdgeSwipe: UIViewRepresentable {
    let onChange: (@MainActor (ChatListSwipePhase) -> Void)?

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> InstallingView {
        let coordinator = context.coordinator
        coordinator.recognizer.addTarget(coordinator, action: #selector(Coordinator.swiped))
        coordinator.recognizer.delegate = coordinator
        return InstallingView(recognizer: coordinator.recognizer)
    }

    func updateUIView(_ view: InstallingView, context: Context) {
        // A swipe that has begun is followed to its end.
        if let onChange { context.coordinator.onChange = onChange }
        context.coordinator.isEnabled = onChange != nil
    }

    static func dismantleUIView(_ view: InstallingView, coordinator: Coordinator) {
        coordinator.recognizer.view?.removeGestureRecognizer(coordinator.recognizer)
    }

    @MainActor
    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        let recognizer = UIScreenEdgePanGestureRecognizer()
        var onChange: @MainActor (ChatListSwipePhase) -> Void = { _ in }
        var isEnabled = false

        @objc func swiped() {
            guard let view = recognizer.view else { return }
            let direction: CGFloat = recognizer.edges == .right ? -1 : 1
            let distance = recognizer.translation(in: view).x * direction
            switch recognizer.state {
            case .began:
                onChange(.began)
            case .changed:
                onChange(.moved(distance, width: view.bounds.width))
            case .ended:
                let speed = recognizer.velocity(in: view).x * direction
                onChange(.ended(predicted: distance + speed * 0.2, width: view.bounds.width))
            case .cancelled, .failed:
                onChange(.ended(predicted: 0, width: view.bounds.width))
            default:
                break
            }
        }

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool { isEnabled }

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldBeRequiredToFailBy other: UIGestureRecognizer
        ) -> Bool { other is UIPanGestureRecognizer }
    }

    final class InstallingView: UIView {
        private let recognizer: UIScreenEdgePanGestureRecognizer

        init(recognizer: UIScreenEdgePanGestureRecognizer) {
            self.recognizer = recognizer
            super.init(frame: .zero)
            isUserInteractionEnabled = false
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("Not used from a storyboard") }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            var responder = next
            while let current = responder, !(current is UIViewController) { responder = current.next }
            guard window != nil, let screen = (responder as? UIViewController)?.view else { return }
            recognizer.edges = effectiveUserInterfaceLayoutDirection == .rightToLeft ? .right : .left
            screen.addGestureRecognizer(recognizer)
        }
    }
}
