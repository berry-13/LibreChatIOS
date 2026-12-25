import Observation
import SwiftUI
import UIKit

struct ReplyBlocksView: View {
    let blocks: [ReplyBlock]
    var spacing: CGFloat = 12

    var body: some View {
        VStack(alignment: .leading, spacing: spacing) {
            ForEach(blocks) { block in
                ReplyBlockView(block: block).equatable()
            }
        }
    }
}

private struct ReplyBlockView: View, @MainActor Equatable {
    let block: ReplyBlock

    var body: some View {
        switch block.kind {
        case let .paragraph(text):
            Text(text)
                .lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)
                .modifier(Selectable())
        case let .heading(level, text):
            Text(text)
                .font(Self.headingFont(level))
                .fixedSize(horizontal: false, vertical: true)
                .modifier(Selectable())
                .padding(.top, block.id == 0 ? 0 : 8)
                .accessibilityAddTraits(.isHeader)
        case let .code(language, code):
            if Without.code { Color.clear.frame(height: 200) } else { CodeBlock(language: language, code: code) }
        case let .quote(blocks):
            ReplyBlocksView(blocks: blocks)
                .opacity(0.75)
                .padding(.leading, 14)
                .overlay(alignment: .leading) {
                    Capsule().fill(.tertiary).frame(width: 3)
                }
        case let .list(items):
            ReplyListView(items: items)
        case let .table(table):
            if Without.tables { Color.clear.frame(height: 235) } else { ReplyTableView(table: table) }
        case .divider:
            Divider().padding(.vertical, 4)
        }
    }

    private static func headingFont(_ level: Int) -> Font {
        switch level {
        case 1: .title2.bold()
        case 2: .title3.bold()
        case 3: .headline
        default: .subheadline.weight(.semibold)
        }
    }
}

private struct ReplyListView: View {
    let items: [ReplyListItem]

    var body: some View {
        // The last number is the widest, so every item starts at the same place.
        let widestMarker = items.last?.marker ?? ""
        VStack(alignment: .leading, spacing: 8) {
            ForEach(items) { item in
                row(item, widestMarker: widestMarker)
            }
        }
    }

    @ViewBuilder
    private func row(_ item: ReplyListItem, widestMarker: String) -> some View {
        let content = HStack(alignment: .firstTextBaseline, spacing: 8) {
            ZStack(alignment: .trailing) {
                Text(widestMarker).hidden()
                Text(item.marker)
            }
            .monospacedDigit()
            .accessibilityHidden(!item.isNumbered)
            ReplyBlocksView(blocks: item.blocks, spacing: 8)
        }
        // A number is read together with its line, unless there is more in the
        // item that has to be reachable on its own.
        if item.isNumbered, item.blocks.count == 1, case .paragraph? = item.blocks.first?.kind {
            content.accessibilityElement(children: .combine)
        } else {
            content
        }
    }
}

/// Code as it was written: long lines scroll sideways inside the block.
struct CodeBlock: View {
    let language: String?
    let code: String
    @ScaledMetric private var headerHeight: CGFloat = 44

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(language ?? "Code")
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .accessibilityLabel(language.map { "Code in \($0)" } ?? "Code")
                Spacer(minLength: 12)
                CopyButton(title: "Copy", spokenTitle: "Copy code", text: code)
                    .buttonStyle(QuietActionButtonStyle())
                    .fontWeight(.medium)
                    .lineLimit(1)
                    .accessibilityIdentifier("copy-code")
            }
            .font(.footnote)
            .frame(minHeight: headerHeight)
            .padding(.horizontal, 14)
            BlockLine()
            SidewaysScroll(background: Color(uiColor: .secondarySystemBackground)) {
                Text(code)
                    .font(.system(.callout, design: .monospaced))
                    .modifier(Selectable())
                    .padding(14)
            }
        }
        .foregroundStyle(.primary)
        .background(Color(uiColor: .secondarySystemBackground))
        .modifier(Clipped())
        // Code reads from the left in every language.
        .environment(\.layoutDirection, .leftToRight)
        .accessibilityElement(children: .contain)
    }
}

/// What is wider than the chat scrolls inside its own block. An edge fades
/// while there is more behind it, instead of cutting a letter in half.
private struct SidewaysScroll<Content: View>: View {
    let background: Color
    @ViewBuilder let content: Content
    @State private var edges = SidewaysEdges()

    var body: some View {
        let scroll = ScrollView(.horizontal) { content }
            .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
        if Without.scroll {
            Color.clear.overlay(alignment: .topLeading) { content.fixedSize() }.clipped().frame(height: 200)
        } else if Without.fades {
            scroll
        } else if #available(iOS 18.0, *) {
            scroll
                .onScrollGeometryChange(for: SidewaysEdges.Hidden.self) { geometry in
                    SidewaysEdges.Hidden(
                        left: geometry.contentOffset.x > 1,
                        right: geometry.contentOffset.x + geometry.containerSize.width < geometry.contentSize.width - 1
                    )
                } action: { _, hidden in
                    edges.hidden = hidden
                }
                .overlay { SidewaysFades(edges: edges, background: background) }
        } else {
            scroll
        }
    }
}

/// Kept off `SidewaysScroll`, which would build its whole table or code again
/// each time an edge changes, also while the block first comes into sight.
@MainActor
@Observable
private final class SidewaysEdges {
    struct Hidden: Equatable {
        var left = false
        var right = false
    }

    var hidden = Hidden()
}

private struct SidewaysFades: View {
    let edges: SidewaysEdges
    let background: Color

    var body: some View {
        HStack(spacing: 0) {
            if edges.hidden.left { fade(from: .leading) }
            Spacer(minLength: 0)
            if edges.hidden.right { fade(from: .trailing) }
        }
        // Sides of the screen, also where text reads from the right.
        .environment(\.layoutDirection, .leftToRight)
        .allowsHitTesting(false)
    }

    private func fade(from edge: UnitPoint) -> some View {
        LinearGradient(
            colors: [background, background.opacity(0)],
            startPoint: edge, endPoint: edge == .leading ? .trailing : .leading
        )
        .frame(width: 28)
    }
}

/// `Divider` nearly disappears on the darker block backgrounds.
private struct BlockLine: View {
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        Color(uiColor: .opaqueSeparator).frame(height: 1 / displayScale)
    }
}

private struct ReplyTableView: View {
    let table: ReplyTable
    @ScaledMetric private var widestColumn: CGFloat = 220
    @Environment(\.displayScale) private var displayScale
    @Environment(\.legibilityWeight) private var legibilityWeight

    var body: some View {
        SidewaysScroll(background: Color(uiColor: .systemBackground)) {
            // A long chat has hundreds of cells, so a cell is only its text.
            // The layout adds the space around it and places the lines.
            ReplyTableLayout(
                table: table,
                style: .init(widestColumn: widestColumn, isBold: legibilityWeight == .bold),
                lineHeight: 1 / displayScale
            ) {
                ForEach(0..<table.rows.count * table.columns.count, id: \.self) { index in
                    cell(row: index / table.columns.count, column: index % table.columns.count)
                }
                ForEach(0..<max(table.rows.count - 1, 0), id: \.self) { _ in
                    Color(uiColor: .opaqueSeparator)
                }
            }
        }
        .modifier(Selectable())
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Table")
    }

    private func cell(row: Int, column: Int) -> some View {
        let text = table.rows[row][column]
        let alignment = table.columns[column]
        return Text(text)
            .font(row == 0 ? .subheadline.weight(.semibold) : .subheadline)
            .accessibilityLabel(Text(label(text, row: row, column: column)))
            .multilineTextAlignment(alignment == .trailing ? .trailing : alignment == .center ? .center : .leading)
            .modifier(CellLabel(isEmpty: text.characters.isEmpty))
    }

    /// Below the first row a cell is read with the name of its column.
    private func label(_ text: AttributedString, row: Int, column: Int) -> String {
        let value = String(text.characters)
        let name = String(table.rows[0][column].characters)
        return row == 0 || name.isEmpty ? value : "\(name), \(value)"
    }
}

/// Columns as wide as their longest cell, up to a limit where text wraps.
/// `Grid` never wraps inside a sideways scroll view. First come the cells, row
/// by row, then the lines between the rows.
private struct ReplyTableLayout: Layout {
    let table: ReplyTable
    let style: ReplyTableSizes.TextStyle
    let lineHeight: CGFloat
    private let rowPadding: CGFloat = 10

    init(table: ReplyTable, style: ReplyTableSizes.TextStyle, lineHeight: CGFloat) {
        self.table = table
        self.style = style
        self.lineHeight = lineHeight
    }

    func makeCache(subviews: Subviews) -> ReplyTableSizes.Sizes {
        table.measured.sizes(for: style) { measure(subviews) }
    }

    func sizeThatFits(
        proposal: ProposedViewSize, subviews: Subviews, cache: inout ReplyTableSizes.Sizes
    ) -> CGSize {
        CGSize(width: cache.columns.reduce(0, +), height: cache.rows.reduce(0, +))
    }

    func placeSubviews(
        in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ReplyTableSizes.Sizes
    ) {
        let cellCount = cache.rows.count * cache.columns.count
        guard subviews.count >= cellCount else { return }
        var y = bounds.minY
        for row in cache.rows.indices {
            var x = bounds.minX
            for column in cache.columns.indices {
                let width = cache.columns[column] - gap(after: column)
                let (offset, anchor): (CGFloat, UnitPoint) = switch table.columns[column] {
                case .leading: (0, .topLeading)
                case .center: (width / 2, .top)
                case .trailing: (width, .topTrailing)
                }
                subviews[row * cache.columns.count + column].place(
                    at: CGPoint(x: x + offset, y: y + rowPadding), anchor: anchor,
                    proposal: ProposedViewSize(width: width, height: nil)
                )
                x += cache.columns[column]
            }
            y += cache.rows[row]
            if subviews.indices.contains(cellCount + row) {
                subviews[cellCount + row].place(
                    at: CGPoint(x: bounds.minX, y: y - lineHeight),
                    proposal: ProposedViewSize(width: bounds.width, height: lineHeight)
                )
            }
        }
    }

    private func gap(after column: Int) -> CGFloat {
        column == table.columns.count - 1 ? 0 : 20
    }

    private func measure(_ subviews: Subviews) -> ReplyTableSizes.Sizes {
        let columnCount = table.columns.count
        let cells = subviews.prefix(table.rows.count * columnCount)
        var columns = Array(repeating: CGFloat.zero, count: columnCount)
        let unwrapped = cells.map { $0.sizeThatFits(.unspecified) }
        for (index, size) in unwrapped.enumerated() {
            let column = index % columnCount
            columns[column] = max(columns[column], min(size.width + gap(after: column), style.widestColumn).rounded(.up))
        }
        var rows = Array(repeating: CGFloat.zero, count: table.rows.count)
        for (index, cell) in cells.enumerated() {
            let column = index % columnCount
            let width = columns[column] - gap(after: column)
            // Only a cell that has to wrap is measured again.
            let height = unwrapped[index].width <= width
                ? unwrapped[index].height
                : cell.sizeThatFits(ProposedViewSize(width: width, height: nil)).height
            rows[index / columnCount] = max(rows[index / columnCount], (height + 2 * rowPadding).rounded(.up))
        }
        return .init(columns: columns, rows: rows)
    }
}

private struct CellLabel: ViewModifier {
    let isEmpty: Bool
    func body(content: Content) -> some View {
        if Without.labels { content } else { content.accessibilityHidden(isEmpty) }
    }
}

private struct Clipped: ViewModifier {
    func body(content: Content) -> some View {
        if Without.clip { content } else { content.clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous)) }
    }
}

private struct Selectable: ViewModifier {
    func body(content: Content) -> some View {
        if Without.selection { content } else { content.textSelection(.enabled) }
    }
}
