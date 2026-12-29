import SwiftUI

/// How far a held bar stands over what scrolls behind it, and the keyboard with it.
@MainActor
@Observable
final class HeldBarRoom {
    nonisolated static let way = ProcessInfo.processInfo.environment["PREVIEW_ROOM"] ?? ""
    /// A new page starts with the room the last one needed.
    private static var last: CGFloat = 78
    fileprivate var bar: CGFloat = 0
    fileprivate var room: CGFloat = HeldBarRoom.last {
        didSet { Self.last = room }
    }
    /// While someone reads further up, the keyboard lies over the page. A lazy list
    /// that gets less room guesses all its heights anew, and the page would jump.
    fileprivate private(set) var liesBelowKeyboard = false
    fileprivate var page: CGFloat = 0
    fileprivate var free: CGFloat = 0
    @ObservationIgnored private var isUp = false
    @ObservationIgnored private var isReading = false

    var overlap: CGFloat { max(0, bar - room) + covered }
    /// How much of the page lies below the keyboard.
    var covered: CGFloat { liesBelowKeyboard ? max(0, page - free) : 0 }

    /// Known before the keyboard comes: iOS takes the room from the page first and
    /// tells about the keyboard later. While it is open only the end changes this.
    func follows(_ isFollowing: Bool) {
        isReading = !isFollowing
        if isFollowing || !isUp { decide() }
    }

    /// Text that is written in the page itself has to stay in sight.
    func keyboard(isUp: Bool, writesInTheBox: Bool) {
        PreviewWay.log("keyboard \(isUp) box \(writesInTheBox) below \(liesBelowKeyboard) page \(page) free \(free)")
        self.isUp = isUp
        if !isUp { decide() } else if !writesInTheBox { liesBelowKeyboard = false }
    }

    private func decide() {
        let new = isReading && Self.way.contains("cover")
        if liesBelowKeyboard != new { liesBelowKeyboard = new }
    }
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
    func bottomBar(holds: Bool, room: HeldBarRoom, @ViewBuilder content: () -> some View) -> some View {
        modifier(PageOverBar(room: room))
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
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { room.bar = $0 }
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { room.room = $0 }
        }
    }

    func staysAboveBar(_ room: HeldBarRoom) -> some View {
        modifier(StaysAboveBar(room: room))
    }
}

private struct PageOverBar: ViewModifier {
    let room: HeldBarRoom

    func body(content: Content) -> some View {
        content
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { room.page = $0 }
            .safeAreaInset(edge: .bottom, spacing: 0) { Color.clear.frame(height: room.room) }
            .ignoresSafeArea(room.liesBelowKeyboard ? .keyboard : [], edges: .bottom)
            // Around the bar and above the keyboard.
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { room.free = $0 - room.room }
    }
}

/// Reads the overlap by itself, so the chat is not drawn again for it.
private struct StaysAboveBar: ViewModifier {
    let room: HeldBarRoom

    func body(content: Content) -> some View {
        content.offset(y: -room.overlap)
    }
}
