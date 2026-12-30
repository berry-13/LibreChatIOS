import os
import SwiftUI

/// When the keyboard comes, the lazy list measures itself anew and for a
/// moment takes itself for much shorter. The chat would then jump to another
/// message, so while someone reads further up that moment does not count.
struct SteadyHeight<Content: View>: View {
    let known: KnownHeight
    let rows: Int
    @ViewBuilder let content: Content
    @State private var looks = 0

    var body: some View {
        SteadyLayout(known: known, rows: rows, looks: looks) { content }
            .task(id: ObjectIdentifier(known)) {
                // Nothing measures the list again after a long part was folded away.
                for await _ in known.doubts() {
                    try? await Task.sleep(for: .milliseconds(300))
                    PreviewWay.log("shorter list not believed, still doubted \(known.isDoubted)")
                    if known.isDoubted { looks += 1 }
                }
            }
    }
}

private struct SteadyLayout: Layout {
    let known: KnownHeight
    let rows: Int
    /// Another number measures again.
    let looks: Int

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache _: inout ()) -> CGSize {
        guard let list = subviews.first else { return .zero }
        let size = list.sizeThatFits(ProposedViewSize(width: proposal.width, height: nil))
        let height = known.height(
            for: size.height, width: proposal.width, rows: rows, at: ProcessInfo.processInfo.systemUptime
        )
        return CGSize(width: size.width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal _: ProposedViewSize, subviews: Subviews, cache _: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(width: bounds.width, height: nil))
    }
}

/// SwiftUI may measure on any thread.
final class KnownHeight: Sendable {
    private struct State {
        var height: CGFloat = 0
        var width: CGFloat?
        var rows = 0
        var isReading = false
        /// More than the keyboard and the message box take away.
        var isFarUp = false
        /// How far down the lower edge of the screen is.
        var read: CGFloat = 0
        var doubtedAt: TimeInterval?
        /// Before the list took itself for much longer while the page was at its end.
        var before: (height: CGFloat, at: TimeInterval)?
        var doubts: AsyncStream<Void>.Continuation?
    }

    /// Anything less is believed at once.
    private static let far: CGFloat = 3_000
    private let state = OSAllocatedUnfairLock(initialState: State())

    func setDistanceFromBottom(_ distance: CGFloat) {
        state.withLock {
            $0.isReading = distance > 96
            $0.isFarUp = distance > 600
            $0.read = $0.height - distance
        }
    }

    var isDoubted: Bool {
        state.withLock { $0.doubtedAt != nil }
    }

    /// One for each time a shorter list is not believed. Only the last caller hears them.
    func doubts() -> AsyncStream<Void> {
        let (doubts, continuation) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
        state.withLock { $0.doubts = continuation }
        return doubts
    }

    /// A list that is still that short a quarter of a second later really is,
    /// unless it would end above what is on the screen: then after two seconds.
    /// At the end of the page the wrong height is the long one. It also makes the page
    /// look as if someone read further up, and the page would stay empty for that long.
    func height(for new: CGFloat, width: CGFloat?, rows: Int, at time: TimeInterval) -> CGFloat {
        state.withLock { state in
            let isSameList = state.width == width && state.rows == rows
            let isBack = state.before.map { abs(new - $0.height) < Self.far && time - $0.at < 3 } ?? false
            if state.isReading, isSameList, !isBack, new < state.height - Self.far,
               time - (state.doubtedAt ?? time) < (new < state.read - Self.far ? 2 : 0.25) {
                state.doubtedAt = state.doubtedAt ?? time
                state.doubts?.yield()
                return state.height
            }
            if !isSameList || abs(new - state.height) > Self.far {
                let isTooLong = isSameList && !state.isFarUp && new > state.height
                state.before = isTooLong ? (state.height, time) : nil
            }
            state.height = new
            state.width = width
            state.rows = rows
            state.doubtedAt = nil
            return new
        }
    }
}
