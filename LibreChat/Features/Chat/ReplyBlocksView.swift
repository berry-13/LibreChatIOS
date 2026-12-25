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
                .textSelection(.enabled)
        case let .heading(level, text):
            Text(text)
                .font(Self.headingFont(level))
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
                .padding(.top, block.id == 0 ? 0 : 8)
                .accessibilityAddTraits(.isHeader)
        case let .code(language, code):
            CodeBlock(language: language, code: code)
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
            ReplyTableView(table: table)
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
                    .textSelection(.enabled)
                    .padding(14)
            }
        }
        .foregroundStyle(.primary)
        .background(Color(uiColor: .secondarySystemBackground))
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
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
        if #available(iOS 18.0, *) {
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

    var body: some View {
        SidewaysScroll(background: Color(uiColor: .systemBackground)) {
            ReplyTableLayout(columnCount: table.columns.count, widestColumn: widestColumn) {
                ForEach(Array(table.rows.enumerated()), id: \.offset) { rowIndex, row in
                    ForEach(Array(row.enumerated()), id: \.offset) { column, text in
                        cell(text, row: rowIndex, column: column)
                    }
                }
            }
        }
        .textSelection(.enabled)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Table")
    }

    private func cell(_ text: AttributedString, row: Int, column: Int) -> some View {
        let alignment = table.columns[column]
        return Text(text)
            .font(row == 0 ? .subheadline.weight(.semibold) : .subheadline)
            .multilineTextAlignment(alignment == .trailing ? .trailing : alignment == .center ? .center : .leading)
            .padding(.vertical, 10)
            .padding(.trailing, column == table.columns.count - 1 ? 0 : 20)
            .frame(
                maxWidth: .infinity, maxHeight: .infinity,
                alignment: alignment == .trailing ? .topTrailing : alignment == .center ? .top : .topLeading
            )
            .overlay(alignment: .bottom) {
                if row < table.rows.count - 1 {
                    Color(uiColor: .opaqueSeparator).frame(height: 1 / displayScale)
                }
            }
            .accessibilityLabel(label(text, row: row, column: column))
            .accessibilityHidden(text.characters.isEmpty)
    }

    /// Below the first row a cell is read with the name of its column.
    private func label(_ text: AttributedString, row: Int, column: Int) -> String {
        let value = String(text.characters)
        let name = String(table.rows[0][column].characters)
        return row == 0 || name.isEmpty ? value : "\(name), \(value)"
    }
}

/// Columns as wide as their longest cell, up to a limit where text wraps.
/// `Grid` never wraps inside a sideways scroll view.
private struct ReplyTableLayout: Layout {
    struct Sizes {
        var columns: [CGFloat]
        var rows: [CGFloat]
    }

    let columnCount: Int
    let widestColumn: CGFloat

    func makeCache(subviews: Subviews) -> Sizes {
        guard columnCount > 0 else { return Sizes(columns: [], rows: []) }
        var columns = Array(repeating: CGFloat.zero, count: columnCount)
        let unwrapped = subviews.map { $0.sizeThatFits(.unspecified) }
        for (index, size) in unwrapped.enumerated() {
            columns[index % columnCount] = max(columns[index % columnCount], min(size.width, widestColumn).rounded(.up))
        }
        var rows = Array(repeating: CGFloat.zero, count: subviews.count / columnCount)
        for (index, cell) in subviews.enumerated() where rows.indices.contains(index / columnCount) {
            // Only a cell that has to wrap is measured again.
            let height = unwrapped[index].width <= widestColumn
                ? unwrapped[index].height
                : cell.sizeThatFits(ProposedViewSize(width: columns[index % columnCount], height: nil)).height
            rows[index / columnCount] = max(rows[index / columnCount], height.rounded(.up))
        }
        return Sizes(columns: columns, rows: rows)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Sizes) -> CGSize {
        CGSize(width: cache.columns.reduce(0, +), height: cache.rows.reduce(0, +))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Sizes) {
        var y = bounds.minY
        for row in cache.rows.indices {
            var x = bounds.minX
            for column in cache.columns.indices {
                let size = CGSize(width: cache.columns[column], height: cache.rows[row])
                subviews[row * columnCount + column].place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
                x += size.width
            }
            y += cache.rows[row]
        }
    }
}

/// The whole reply as one text, to select any part of it.
struct SelectTextSheet: View {
    let text: String
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            SelectableText(text: text)
                .ignoresSafeArea(edges: .bottom)
                .navigationTitle("Select Text")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { dismiss() }
                    }
                }
        }
    }
}

private struct SelectableText: UIViewRepresentable {
    let text: String

    func makeUIView(context: Context) -> UITextView {
        let view = UITextView()
        view.isEditable = false
        view.font = .preferredFont(forTextStyle: .body)
        view.adjustsFontForContentSizeCategory = true
        view.textContainerInset = UIEdgeInsets(top: 16, left: 16, bottom: 32, right: 16)
        view.text = text
        return view
    }

    func updateUIView(_ view: UITextView, context: Context) {
        if view.text != text { view.text = text }
    }
}
