import SwiftUI

enum MessageBoxSlot {
    /// `copy` is the text of the field once more, invisible.
    case field, copy, leading, options, trailing
}

struct MessageBoxSlotKey: LayoutValueKey {
    static let defaultValue = MessageBoxSlot.field
}

/// One row at rest (plus, text, buttons), two when open (text above the
/// controls). One layout holds both, so the text field keeps its identity,
/// and with it the keyboard, while the box changes shape.
struct MessageBoxLayout: Layout {
    let isOpen: Bool

    private static let edge: CGFloat = 6
    private static let fieldEdge: CGFloat = 16
    private static let fieldTop: CGFloat = 14
    private static let rowHeight: CGFloat = 44
    /// What a field adds to the height of the same lines in a text.
    private static let fieldExtra: CGFloat = 2

    private struct Measured {
        var leading = CGSize.zero
        var trailing = CGSize.zero
        var field = CGSize.zero
        var height: CGFloat = 0
    }

    private func view(_ slot: MessageBoxSlot, in subviews: Subviews) -> LayoutSubview? {
        subviews.first { $0[MessageBoxSlotKey.self] == slot }
    }

    private func measure(width: CGFloat, subviews: Subviews) -> Measured {
        var result = Measured()
        result.leading = view(.leading, in: subviews)?.sizeThatFits(.unspecified) ?? .zero
        result.trailing = view(.trailing, in: subviews)?.sizeThatFits(.unspecified) ?? .zero
        let fieldWidth = isOpen
            ? width - 2 * Self.fieldEdge
            : width - 2 * Self.edge - result.leading.width - result.trailing.width
        result.field = view(.field, in: subviews)?
            .sizeThatFits(ProposedViewSize(width: max(fieldWidth, 0), height: nil)) ?? .zero
        // A text put into the resting box keeps the height it had in that narrow
        // row after the box has opened. Its copy knows how many lines it needs.
        if let copy = view(.copy, in: subviews)?
            .sizeThatFits(ProposedViewSize(width: max(fieldWidth, 0), height: nil)) {
            result.field.height = min(result.field.height, copy.height + Self.fieldExtra)
        }
        result.field.width = max(fieldWidth, 0)
        result.height = isOpen
            ? Self.fieldTop + result.field.height + 4 + Self.rowHeight + Self.edge
            : max(result.field.height, Self.rowHeight) + 2 * Self.edge
        return result
    }

    private func width(for proposal: ProposedViewSize) -> CGFloat {
        guard let width = proposal.width, width.isFinite else { return 320 }
        return width
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = width(for: proposal)
        return CGSize(width: width, height: measure(width: width, subviews: subviews).height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let measured = measure(width: bounds.width, subviews: subviews)
        let rowY = isOpen ? bounds.maxY - Self.edge - Self.rowHeight / 2 : bounds.midY
        view(.leading, in: subviews)?.place(
            at: CGPoint(x: bounds.minX + Self.edge, y: rowY), anchor: .leading, proposal: .unspecified
        )
        view(.trailing, in: subviews)?.place(
            at: CGPoint(x: bounds.maxX - Self.edge, y: rowY), anchor: .trailing, proposal: .unspecified
        )
        let fieldOrigin = isOpen
            ? CGPoint(x: bounds.minX + Self.fieldEdge, y: bounds.minY + Self.fieldTop)
            : CGPoint(x: bounds.minX + Self.edge + measured.leading.width, y: bounds.midY - measured.field.height / 2)
        view(.field, in: subviews)?.place(at: fieldOrigin, proposal: ProposedViewSize(measured.field))
        view(.copy, in: subviews)?.place(at: fieldOrigin, proposal: ProposedViewSize(measured.field))
        let options = bounds.width - 2 * Self.edge - measured.leading.width - measured.trailing.width
        view(.options, in: subviews)?.place(
            at: CGPoint(x: bounds.minX + Self.edge + measured.leading.width, y: rowY),
            anchor: .leading,
            proposal: ProposedViewSize(width: max(options, 0), height: Self.rowHeight)
        )
    }
}
