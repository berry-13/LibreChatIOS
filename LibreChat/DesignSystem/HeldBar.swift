import SwiftUI

/// How far a held bar stands over what scrolls behind it.
@MainActor
@Observable
final class HeldBarRoom {
    fileprivate var bar: CGFloat = 0
    fileprivate var room: CGFloat = 0

    var overlap: CGFloat { max(0, bar - room) }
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
        safeAreaInset(edge: .bottom, spacing: 0) {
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

/// Reads the overlap by itself, so the chat is not drawn again for it.
private struct StaysAboveBar: ViewModifier {
    let room: HeldBarRoom

    func body(content: Content) -> some View {
        content.offset(y: -room.overlap)
    }
}
