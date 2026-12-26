import Foundation
import LibreChatDomain
import os

/// A piece of a reply that is drawn on its own. While a reply arrives only
/// its last block changes, so the ones above are not laid out again.
struct ReplyBlock: Equatable, Identifiable {
    enum Kind: Equatable {
        case paragraph(AttributedString)
        case heading(level: Int, AttributedString)
        case code(language: String?, String)
        case quote([ReplyBlock])
        case list([ReplyListItem])
        case table(ReplyTable)
        case divider
    }

    /// Its place among its neighbours, which stays the same as text arrives.
    let id: Int
    let kind: Kind
}

struct ReplyListItem: Equatable, Identifiable {
    let id: Int
    let marker: String
    let isNumbered: Bool
    let blocks: [ReplyBlock]
}

struct ReplyTable: Equatable {
    enum Alignment: Equatable {
        case leading, center, trailing
    }

    let columns: [Alignment]
    /// The first row names the columns. Every row has a cell for each column.
    let rows: [[AttributedString]]
    /// Kept with the reply, so a table that scrolls back into sight is not
    /// measured again.
    let measured = ReplyTableSizes()
}

/// The way to the block that search found, through lists and quotes.
struct FoundPath: Equatable {
    let words: SearchWords
    /// How far into the block the words are, for one longer than the screen.
    let share: Double
    private var steps: ArraySlice<Int>

    /// It ends at this block.
    var isHere: Bool { steps.isEmpty }

    func next(_ id: Int) -> FoundPath? {
        guard steps.first == id else { return nil }
        var next = self
        next.steps.removeFirst()
        return next
    }

    /// To the first block with the most of the words.
    init?(to words: SearchWords, in blocks: [ReplyBlock]) {
        var best: (score: Int, path: [Int], share: Double) = (0, [], 0)
        func visit(_ blocks: [ReplyBlock], _ path: [Int]) {
            for block in blocks {
                let path = path + [block.id]
                let text: String
                var isCode = false
                switch block.kind {
                case let .paragraph(value), let .heading(_, value): text = String(value.characters)
                case let .code(_, value):
                    text = value
                    isCode = true
                case let .table(table):
                    text = table.rows.joined().map { String($0.characters) }.joined(separator: " ")
                case let .quote(blocks):
                    visit(blocks, path)
                    continue
                case let .list(items):
                    for item in items { visit(item.blocks, path + [item.id]) }
                    continue
                case .divider: continue
                }
                let score = words.score(in: text)
                if score > best.score { best = (score, path, words.share(in: text, breaksLines: !isCode)) }
            }
        }
        visit(blocks, [])
        guard best.score > 0 else { return nil }
        self.words = words
        share = best.share
        steps = best.path[...]
    }
}

extension ReplyBlock {
    static func blocks(from text: AttributedString) -> [ReplyBlock] {
        let pieces = text.runs[\.presentationIntent].map { intent, range in
            var piece = AttributedString(text[range])
            piece.presentationIntent = nil
            return Piece(path: intent?.components.reversed() ?? [], text: piece)
        }
        return blocks(pieces[...], depth: 0)
    }

    /// Text with the blocks around it, from the outside in.
    private struct Piece {
        let path: [PresentationIntent.IntentType]
        let text: AttributedString

        func block(at depth: Int) -> PresentationIntent.IntentType? {
            depth < path.count ? path[depth] : nil
        }
    }

    private static func blocks(_ pieces: ArraySlice<Piece>, depth: Int) -> [ReplyBlock] {
        groups(pieces, depth: depth).enumerated().map { index, group in
            ReplyBlock(id: index, kind: kind(of: group, depth: depth))
        }
    }

    private static func groups(_ pieces: ArraySlice<Piece>, depth: Int) -> [ArraySlice<Piece>] {
        var groups: [ArraySlice<Piece>] = []
        var start = pieces.startIndex
        for index in pieces.indices.dropFirst()
        where pieces[index].block(at: depth)?.identity != pieces[index - 1].block(at: depth)?.identity {
            groups.append(pieces[start..<index])
            start = index
        }
        if start < pieces.endIndex { groups.append(pieces[start...]) }
        return groups
    }

    private static func kind(of group: ArraySlice<Piece>, depth: Int) -> Kind {
        guard let first = group.first, let block = first.block(at: depth) else { return .paragraph(text(of: group)) }
        switch block.kind {
        case let .header(level):
            return .heading(level: level, text(of: group))
        case let .codeBlock(language):
            var code = String(text(of: group).characters)
            if code.hasSuffix("\n") { code.removeLast() }
            return .code(language: language?.isEmpty == false ? language : nil, code)
        case .blockQuote:
            return .quote(blocks(group, depth: depth + 1))
        case .orderedList, .unorderedList:
            let isNumbered = block.kind == .orderedList
            let level = first.path[..<depth].count { $0.kind == .unorderedList }
            return .list(groups(group, depth: depth + 1).enumerated().map { index, item in
                var ordinal = index + 1
                if case let .listItem(number)? = item.first?.block(at: depth + 1)?.kind { ordinal = number }
                return ReplyListItem(
                    id: index,
                    marker: isNumbered ? "\(ordinal)." : ["•", "◦", "▪"][min(level, 2)],
                    isNumbered: isNumbered,
                    blocks: blocks(item, depth: depth + 2)
                )
            })
        case let .table(columns):
            return .table(table(group, columns: columns, depth: depth + 1))
        case .thematicBreak:
            return .divider
        default:
            return .paragraph(text(of: group))
        }
    }

    private static func table(
        _ group: ArraySlice<Piece>, columns: [PresentationIntent.TableColumn], depth: Int
    ) -> ReplyTable {
        let rows = groups(group, depth: depth).map { row in
            var cells = Array(repeating: AttributedString(), count: columns.count)
            for cell in groups(row, depth: depth + 1) {
                guard case let .tableCell(column)? = cell.first?.block(at: depth + 1)?.kind,
                      cells.indices.contains(column) else { continue }
                cells[column] = text(of: cell)
            }
            return cells
        }
        return ReplyTable(
            columns: columns.map { column in
                switch column.alignment {
                case .center: .center
                case .right: .trailing
                default: .leading
                }
            },
            rows: rows
        )
    }

    private static func text(of group: ArraySlice<Piece>) -> AttributedString {
        group.reduce(into: AttributedString()) { $0.append($1.text) }
    }
}

/// How wide and high the columns and rows of a table came out. It says nothing
/// about what is in the table, so all of them are equal.
final class ReplyTableSizes: Equatable, Sendable {
    struct Sizes {
        var columns: [CGFloat] = []
        var rows: [CGFloat] = []
    }

    /// Everything besides the table itself that changes how large it is.
    struct TextStyle: Equatable {
        let widestColumn: CGFloat
        let isBold: Bool
    }

    private let last = OSAllocatedUnfairLock<(style: TextStyle, sizes: Sizes)?>(initialState: nil)

    func sizes(for style: TextStyle, measure: () -> Sizes) -> Sizes {
        if let last = last.withLock({ $0 }), last.style == style { return last.sizes }
        let sizes = measure()
        last.withLock { $0 = (style, sizes) }
        return sizes
    }

    static func == (_: ReplyTableSizes, _: ReplyTableSizes) -> Bool { true }
}

/// What can already be drawn of Markdown that is still arriving. Markdown is
/// only clear once the next characters are there: `-` under a paragraph makes
/// it a heading until a word follows, and a table is loose pipes until its
/// second line.
enum ArrivingMarkdown {
    private static let marks = Set("#-=*+_`~>|:. \t0123456789")

    static func drawable(_ text: String) -> String {
        var lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        if let last = lines.last, last.allSatisfy(marks.contains) { lines.removeLast() }
        if let last = lines.last, isTableRow(last), !isTableRow(lines.dropLast().last ?? "") { lines.removeLast() }
        guard let last = lines.last else { return "" }
        let isInsideCode = !lines.count { line in
            let start = line.drop { $0 == " " }
            return start.hasPrefix("```") || start.hasPrefix("~~~")
        }.isMultiple(of: 2)
        if !isInsideCode { lines[lines.count - 1] = closed(last) }
        return lines.joined(separator: "\n")
    }

    private static func isTableRow(_ line: Substring) -> Bool {
        line.drop { $0 == " " }.hasPrefix("|")
    }

    /// Ends inline code or bold text that was opened on this line.
    private static func closed(_ line: Substring) -> Substring {
        for mark in ["`", "**"] where !(line.components(separatedBy: mark).count - 1).isMultiple(of: 2) {
            if line.hasSuffix(mark) { return line.dropLast(mark.count) }
            let end = line.lastIndex { $0 != " " } ?? line.startIndex
            return line[...end] + Substring(mark)
        }
        return line
    }
}
