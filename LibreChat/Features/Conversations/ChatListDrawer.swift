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
    /// 0 is closed, 1 is open.
    @State private var openness: CGFloat = 0
    @State private var isMounted = false

    func body(content: Content) -> some View {
        content
            .accessibilityHidden(isMounted)
            .background {
                LeadingEdgeSwipe(isEnabled: !isMounted) { phase in follow(phase) }
            }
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

    private func follow(_ phase: LeadingEdgeSwipe.Phase) {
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
            guard !isOpen, openness == 0, isMounted else { return }
            isMounted = false
            onClosed()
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

/// The system's own edge swipe, so scrolling and buttons near the edge keep
/// working. It listens on the screen behind it and not in sheets above.
private struct LeadingEdgeSwipe: UIViewRepresentable {
    enum Phase {
        case began
        case moved(CGFloat, width: CGFloat)
        case ended(predicted: CGFloat, width: CGFloat)
    }

    let isEnabled: Bool
    let onChange: (Phase) -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> InstallingView {
        let coordinator = context.coordinator
        coordinator.recognizer.addTarget(coordinator, action: #selector(Coordinator.swiped))
        coordinator.recognizer.delegate = coordinator
        return InstallingView(recognizer: coordinator.recognizer)
    }

    func updateUIView(_ view: InstallingView, context: Context) {
        context.coordinator.onChange = onChange
        context.coordinator.isEnabled = isEnabled
    }

    static func dismantleUIView(_ view: InstallingView, coordinator: Coordinator) {
        coordinator.recognizer.view?.removeGestureRecognizer(coordinator.recognizer)
    }

    @MainActor
    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        let recognizer = UIScreenEdgePanGestureRecognizer()
        var onChange: (Phase) -> Void = { _ in }
        var isEnabled = true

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

        /// A page opened from the chat keeps the system's swipe back.
        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard isEnabled, let screen = recognizer.view?.next as? UIViewController else { return false }
            return !Self.showsOpenedPage(screen)
        }

        private static func showsOpenedPage(_ screen: UIViewController) -> Bool {
            if let pages = screen as? UINavigationController, pages.viewControllers.count > 1 { return true }
            return screen.children.contains { showsOpenedPage($0) }
        }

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
