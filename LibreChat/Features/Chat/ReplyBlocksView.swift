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
                .foregroundStyle(.secondary)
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
                Text(item.marker).foregroundStyle(.secondary)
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
    @State private var isCopied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(language ?? "Code")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .accessibilityLabel(language.map { "Code in \($0)" } ?? "Code")
                Spacer(minLength: 12)
                Button(action: copy) {
                    Label(isCopied ? "Copied" : "Copy", systemImage: isCopied ? "checkmark" : "doc.on.doc")
                        .font(.caption.weight(.medium))
                        .lineLimit(1)
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .accessibilityLabel(isCopied ? "Copied" : "Copy code")
                .accessibilityIdentifier("copy-code")
            }
            .padding(.horizontal, 14)
            Divider()
            ScrollView(.horizontal) {
                Text(code)
                    .font(.system(.callout, design: .monospaced))
                    .textSelection(.enabled)
                    .padding(14)
            }
            .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
        }
        .foregroundStyle(.primary)
        .background(Color(uiColor: .secondarySystemBackground))
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        // Code reads from the left in every language.
        .environment(\.layoutDirection, .leftToRight)
        .accessibilityElement(children: .contain)
        .task(id: isCopied) {
            guard isCopied, (try? await Task.sleep(for: .seconds(2))) != nil else { return }
            isCopied = false
        }
    }

    private func copy() {
        UIPasteboard.general.string = code
        isCopied = true
        UIAccessibility.post(notification: .announcement, argument: "Code copied")
    }
}

private struct ReplyTableView: View {
    let table: ReplyTable
    @ScaledMetric private var widestColumn: CGFloat = 220

    var body: some View {
        ScrollView(.horizontal) {
            ReplyTableLayout(columnCount: table.columns.count, widestColumn: widestColumn) {
                ForEach(Array(table.rows.enumerated()), id: \.offset) { rowIndex, row in
                    ForEach(Array(row.enumerated()), id: \.offset) { column, text in
                        cell(text, row: rowIndex, column: column)
                    }
                }
            }
        }
        .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Table")
    }

    private func cell(_ text: AttributedString, row: Int, column: Int) -> some View {
        let alignment = table.columns[column]
        return Text(text)
            .font(row == 0 ? .subheadline.weight(.semibold) : .subheadline)
            .multilineTextAlignment(alignment == .trailing ? .trailing : alignment == .center ? .center : .leading)
            .textSelection(.enabled)
            .padding(.vertical, 10)
            .padding(.trailing, column == table.columns.count - 1 ? 0 : 20)
            .frame(
                maxWidth: .infinity, maxHeight: .infinity,
                alignment: alignment == .trailing ? .topTrailing : alignment == .center ? .top : .topLeading
            )
            .overlay(alignment: .bottom) {
                if row < table.rows.count - 1 { Divider() }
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
        for (index, cell) in subviews.enumerated() {
            let width = min(cell.sizeThatFits(.unspecified).width, widestColumn)
            columns[index % columnCount] = max(columns[index % columnCount], width.rounded(.up))
        }
        var rows = Array(repeating: CGFloat.zero, count: subviews.count / columnCount)
        for (index, cell) in subviews.enumerated() where rows.indices.contains(index / columnCount) {
            let height = cell.sizeThatFits(ProposedViewSize(width: columns[index % columnCount], height: nil)).height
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
