import SwiftUI

extension Animation {
    /// How the message box opens and closes. What lies around it moves with it.
    static let messageBox = Animation.snappy(duration: 0.25)
}

/// The room a page has above its bar and the keyboard. While someone reads further
/// up it stays as it was: a long lazy list that gets another room guesses all its
/// heights anew, and the person would land at another message.
@MainActor
@Observable
final class HeldBarRoom {
    /// A new page starts with what the last one needed, so that it opens in place.
    /// The first one with the message box at rest.
    private static var usual: CGFloat = 78

    fileprivate var bar: CGFloat = 0
    /// Whether the message box was open when the bar was last measured.
    fileprivate var isOpen = false
    @ObservationIgnored fileprivate var sizedOpen = false
    fileprivate var room = HeldBarRoom.usual {
        didSet { Self.usual = room }
    }
    fileprivate var withKeyboard: CGFloat = 0
    fileprivate var withoutKeyboard: CGFloat = 0
    /// What the keyboard took when the reading began. Nil while the page follows its
    /// end, which moves out of the way of the keyboard as everywhere in iOS.
    fileprivate private(set) var kept: CGFloat?

    private var keyboard: CGFloat { max(0, withoutKeyboard - withKeyboard) }

    /// How much more of the page than before lies below the keyboard. Less than
    /// zero once a keyboard is gone that was there when the reading began.
    var covered: CGFloat { kept.map { keyboard - $0 } ?? 0 }

    /// The part of its lower margin a page has from before.
    var keptMargin: CGFloat { kept ?? 0 }

    fileprivate var overlap: CGFloat { max(0, bar - room) + covered }

    /// Has to be known before the keyboard moves: iOS tells about it only after it
    /// has taken the room.
    func keepsRoom(_ keeps: Bool) {
        guard keeps != (kept != nil) else { return }
        kept = keeps ? keyboard : nil
    }
}

private struct BarSize: Equatable {
    var height: CGFloat
    var isOpen: Bool
}

/// Keeps the height it has while `holds` is true. What it shows still grows,
/// upwards over the chat. A long lazy list that gets less room measures itself
/// anew, and the person reading further up would land at another message.
struct HeldBar: Layout {
    var holds: Bool

    struct Cache {
        var size: CGSize?
    }

    func makeCache(subviews _: Subviews) -> Cache { Cache() }

    /// The height from before the change is what counts.
    func updateCache(_: inout Cache, subviews _: Subviews) {}

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) -> CGSize {
        let size = subviews.first?.sizeThatFits(proposal) ?? .zero
        guard holds, let held = cache.size, held.width == size.width else { return size }
        return held
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) {
        if !holds || cache.size?.width != bounds.width { cache.size = bounds.size }
        subviews.first?.place(
            at: CGPoint(x: bounds.midX, y: bounds.maxY), anchor: .bottom, proposal: proposal
        )
    }
}

extension View {
    /// A bar below something that scrolls. What scrolls below it fades out, so
    /// no line and no button looks out half cut from behind it. Not the bar of
    /// iOS 26: the screen no longer learns there that someone writes.
    func bottomBar(
        holds: Bool, room: HeldBarRoom, isOpen: Bool, reduceMotion: Bool, @ViewBuilder content: () -> some View
    ) -> some View {
        modifier(PageAboveBar(room: room))
            .overlay(alignment: .bottom) {
                HeldBar(holds: holds) {
                    content().background {
                        let color = Color(uiColor: .systemBackground)
                        VStack(spacing: 0) {
                            LinearGradient(colors: [color.opacity(0), color], startPoint: .top, endPoint: .bottom)
                                .frame(height: 28)
                            color
                        }
                        .padding(.top, -20)
                        .ignoresSafeArea(.container, edges: .bottom)
                        .allowsHitTesting(false)
                    }
                    // Or the fade would be at its new height before the box is.
                    .animation(reduceMotion ? nil : .messageBox, value: isOpen)
                    .onGeometryChange(for: BarSize.self) {
                        BarSize(height: $0.size.height, isOpen: isOpen)
                    } action: {
                        room.bar = $0.height
                        room.isOpen = $0.isOpen
                    }
                }
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
                    let animates = JumpTrial.way.hasSuffix("inset") && room.sizedOpen != isOpen
                    room.sizedOpen = isOpen
                    withAnimation(animates ? .messageBox : nil) { room.room = height }
                }
            }
    }

    func staysAboveBar(_ room: HeldBarRoom) -> some View {
        modifier(StaysAboveBar(room: room))
    }
}

/// The bar lies over the page and not in its safe area, or the page could not keep
/// its room while the bar moves with the keyboard.
private struct PageAboveBar: ViewModifier {
    let room: HeldBarRoom

    func body(content: Content) -> some View {
        content
            .safeAreaInset(edge: .bottom, spacing: 0) {
                Color.clear.frame(height: room.room + room.keptMargin)
            }
            .ignoresSafeArea(room.kept == nil ? [] : .keyboard, edges: .bottom)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { room.withKeyboard = $0 }
            .background {
                Color.clear
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { room.withoutKeyboard = $0 }
                    .ignoresSafeArea(.keyboard, edges: .bottom)
            }
    }
}

/// Room at the end of the page for what the keyboard covers. Around a lazy list, which
/// does not measure itself again for it.
struct RoomForKeyboard: ViewModifier {
    let room: HeldBarRoom

    func body(content: Content) -> some View {
        content.padding(.bottom, room.covered)
    }
}

/// Reads the overlap by itself, so the chat is not drawn again for it.
private struct StaysAboveBar: ViewModifier {
    let room: HeldBarRoom
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .offset(y: -room.overlap)
            // The bar is measured at its new height at once, while it still opens. When it
            // grows for another reason, the box is there at once, and so is this.
            .animation(reduceMotion ? nil : .messageBox, value: room.isOpen)
    }
}
