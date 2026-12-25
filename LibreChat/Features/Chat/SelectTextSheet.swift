import LibreChatDomain
import SwiftUI
import UIKit

/// The whole reply as one text, to select any part of it. It looks like the
/// reply in the chat, and what is copied from it has no Markdown marks.
struct SelectTextSheet: View {
    let message: ChatMessage
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            GeometryReader { geometry in
                SelectableText(blocks: message.selectableBlocks, width: geometry.size.width)
            }
            // The text runs on under the bar and fades there, as in the chat.
            .ignoresSafeArea(edges: .vertical)
            .navigationTitle("Select text")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}

extension ChatMessage {
    /// The text of the reply as it is drawn, without the thinking and tool
    /// steps, which are folded away there too.
    var selectableBlocks: [[ReplyBlock]] {
        let sources = CitationSourceCatalog(attachments: citationAttachments)
        func blocks(_ text: String) -> [ReplyBlock] {
            CitationTextPresentation(
                text: CitationMarkerResolver.resolve(text, sources: sources).cleanedText,
                attachments: [], selectionIDPrefix: "", keepsLineBreaks: author == .user
            ).blocks
        }
        return content.flatMap { part -> [[ReplyBlock]] in
            switch part {
            case let .text(text):
                ArtifactParser.parse(messageID: id, text: text).segments.map { segment in
                    switch segment {
                    case let .text(value): blocks(value)
                    case let .artifact(artifact):
                        [ReplyBlock(id: 0, kind: .heading(level: 4, AttributedString(artifact.title)))]
                    }
                }
            case let .code(code): [[ReplyBlock(id: 0, kind: .code(language: code.language, code.code))]]
            case let .error(error): [[ReplyBlock(id: 0, kind: .paragraph(AttributedString(error.message)))]]
            default: []
            }
        }
    }
}

private struct SelectableText: UIViewRepresentable {
    struct Content: Equatable {
        let blocks: [[ReplyBlock]]
        let width: CGFloat
        let textSize: DynamicTypeSize
    }

    static let margin: CGFloat = 20
    let blocks: [[ReplyBlock]]
    let width: CGFloat

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> UITextView {
        let storage = NSTextStorage()
        let layout = ReplyTextLayout()
        let container = NSTextContainer(size: CGSize(width: 0, height: CGFloat.greatestFiniteMagnitude))
        container.widthTracksTextView = true
        container.lineFragmentPadding = 0
        layout.addTextContainer(container)
        storage.addLayoutManager(layout)
        let view = UITextView(frame: .zero, textContainer: container)
        view.isEditable = false
        view.alwaysBounceVertical = true
        view.textContainerInset = UIEdgeInsets(top: 16, left: Self.margin, bottom: 32, right: Self.margin)
        view.linkTextAttributes = [.underlineStyle: NSUnderlineStyle.single.rawValue]
        return view
    }

    func updateUIView(_ view: UITextView, context: Context) {
        let content = Content(blocks: blocks, width: width, textSize: context.environment.dynamicTypeSize)
        guard width > 0, context.coordinator.content != content else { return }
        context.coordinator.content = content
        view.attributedText = ReplyText.attributed(blocks, width: width - 2 * Self.margin)
    }

    final class Coordinator {
        var content: Content?
    }
}

/// Reply blocks as one attributed text.
@MainActor
struct ReplyText {
    private let width: CGFloat
    private let text = NSMutableAttributedString()

    static func attributed(_ parts: [[ReplyBlock]], width: CGFloat) -> NSAttributedString {
        let builder = ReplyText(width: width)
        for blocks in parts { builder.add(blocks, indent: 0) }
        // The end of the last line.
        if builder.text.length > 0 {
            builder.text.deleteCharacters(in: NSRange(location: builder.text.length - 1, length: 1))
        }
        return builder.text
    }

    private init(width: CGFloat) { self.width = width }

    private struct Style {
        var firstIndent: CGFloat = 0
        var indent: CGFloat = 0
        var before: CGFloat = 0
        var after: CGFloat = 12
        var tabs: [NSTextTab] = []
        var isCode = false
    }

    private func add(_ blocks: [ReplyBlock], indent: CGFloat, spacing: CGFloat = 12) {
        for block in blocks { add(block, indent: indent, spacing: spacing) }
    }

    private func add(_ block: ReplyBlock, indent: CGFloat, spacing: CGFloat) {
        let plain = Style(firstIndent: indent, indent: indent, after: spacing)
        switch block.kind {
        case let .paragraph(content):
            add(Self.inline(content, font: .preferredFont(forTextStyle: .body)), plain)
        case let .heading(level, content):
            var style = plain
            style.before = text.length == 0 ? 0 : 8
            add(Self.inline(content, font: Self.headingFont(level)), style)
        case let .code(_, code):
            let size = UIFont.preferredFont(forTextStyle: .callout).pointSize
            let font = UIFont.monospacedSystemFont(ofSize: size, weight: .regular)
            let padding = ReplyTextLayout.codePadding
            add(
                NSAttributedString(string: code, attributes: [.font: font, .foregroundColor: UIColor.label]),
                Style(
                    firstIndent: indent + padding, indent: indent + padding,
                    before: padding, after: spacing + padding, isCode: true
                ),
                mark: .replyCode
            )
        case let .quote(blocks):
            let start = text.length
            add(blocks, indent: indent + 14)
            let range = NSRange(location: start, length: text.length - start)
            let color = UIColor.label.withAlphaComponent(0.75)
            text.addAttributes([.replyQuote: NSObject(), .foregroundColor: color], range: range)
        case let .list(items):
            add(items, indent: indent, spacing: spacing)
        case let .table(table):
            add(table, indent: indent, spacing: spacing)
        case .divider:
            add(Self.inline(AttributedString(), font: .preferredFont(forTextStyle: .caption2)), plain, mark: .replyDivider)
        }
    }

    private func add(_ items: [ReplyListItem], indent: CGFloat, spacing: CGFloat) {
        let font = UIFont.preferredFont(forTextStyle: .body)
        let markers = items.map { Self.inline(AttributedString($0.marker), font: font) }
        let inner = indent + (markers.map { $0.size().width }.max() ?? 0).rounded(.up) + 8
        for (index, item) in items.enumerated() {
            let line = NSMutableAttributedString(attributedString: markers[index])
            line.append(NSAttributedString(string: "\t", attributes: [.font: font]))
            var rest = item.blocks
            if case let .paragraph(content)? = rest.first?.kind {
                line.append(Self.inline(content, font: font))
                rest.removeFirst()
            }
            let isLast = index == items.count - 1
            add(line, Style(
                firstIndent: indent, indent: inner, after: rest.isEmpty && isLast ? spacing : 8,
                tabs: [NSTextTab(textAlignment: .natural, location: inner)]
            ))
            for block in rest {
                add(block, indent: inner, spacing: isLast && block.id == rest.last?.id ? spacing : 8)
            }
        }
    }

    // MARK: - Tables

    /// Columns where they fit. On a narrow screen each row becomes a few
    /// lines that name their column, because a text cannot scroll sideways.
    private func add(_ table: ReplyTable, indent: CGFloat, spacing: CGFloat) {
        let regular = UIFont.preferredFont(forTextStyle: .subheadline)
        let bold = Self.font(regular, bold: true)
        let rows = table.rows.enumerated().map { index, row in
            row.map { Self.inline($0, font: index == 0 ? bold : regular) }
        }
        var tabs: [NSTextTab] = []
        var start = indent
        for (column, alignment) in table.columns.enumerated() {
            let width = rows.map { $0[column].size().width }.max()?.rounded(.up) ?? 0
            if column > 0 {
                let tab = switch alignment {
                case .leading: NSTextTab(textAlignment: .left, location: start)
                case .center: NSTextTab(textAlignment: .center, location: start + width / 2)
                case .trailing: NSTextTab(textAlignment: .right, location: start + width)
                }
                tabs.append(tab)
            }
            start += width + 20
        }
        if start - 20 <= width || rows.count == 1 {
            for (index, row) in rows.enumerated() {
                let line = NSMutableAttributedString()
                for (column, cell) in row.enumerated() {
                    if column > 0 { line.append(NSAttributedString(string: "\t", attributes: [.font: regular])) }
                    line.append(cell)
                }
                add(line, Style(firstIndent: indent, indent: indent, after: index == rows.count - 1 ? spacing : 8, tabs: tabs))
            }
            return
        }
        for (index, row) in table.rows.enumerated().dropFirst() {
            let filled = row.indices.filter { !row[$0].characters.isEmpty }
            for column in filled {
                let line = NSMutableAttributedString()
                if !table.rows[0][column].characters.isEmpty {
                    line.append(rows[0][column])
                    line.append(NSAttributedString(string: ": ", attributes: [.font: bold, .foregroundColor: UIColor.label]))
                }
                line.append(rows[index][column])
                let endsRow = column == filled.last
                let after = endsRow ? (index == rows.count - 1 ? spacing : 12) : 5
                add(line, Style(firstIndent: indent, indent: indent + 14, after: after))
            }
        }
    }

    // MARK: - Lines and letters

    private func add(_ line: NSAttributedString, _ style: Style, mark: NSAttributedString.Key? = nil) {
        let start = text.length
        text.append(line)
        let ending = line.length > 0
            ? line.attributes(at: line.length - 1, effectiveRange: nil)
            : [.font: UIFont.preferredFont(forTextStyle: .caption2)]
        text.append(NSAttributedString(string: "\n", attributes: ending))
        // Line breaks inside a block do not get the space around it.
        var location = start
        while location < text.length {
            let range = text.mutableString.paragraphRange(for: NSRange(location: location, length: 0))
            let paragraph = NSMutableParagraphStyle()
            paragraph.firstLineHeadIndent = location == start ? style.firstIndent : style.indent
            paragraph.headIndent = style.indent
            paragraph.tailIndent = style.isCode ? -ReplyTextLayout.codePadding : 0
            let lineSpacing: CGFloat = style.isCode ? 0 : 3
            paragraph.lineSpacing = lineSpacing
            paragraph.paragraphSpacingBefore = location == start ? style.before : 0
            // The last line has the space between lines below it as well.
            paragraph.paragraphSpacing = NSMaxRange(range) == text.length ? max(0, style.after - lineSpacing) : 0
            paragraph.tabStops = style.tabs
            paragraph.defaultTabInterval = 28
            // Code reads from the left in every language.
            if style.isCode { paragraph.baseWritingDirection = .leftToRight }
            text.addAttribute(.paragraphStyle, value: paragraph, range: range)
            location = NSMaxRange(range)
        }
        if let mark {
            text.addAttribute(mark, value: NSObject(), range: NSRange(location: start, length: text.length - start))
        }
    }

    private static func inline(_ content: AttributedString, font: UIFont) -> NSAttributedString {
        let result = NSMutableAttributedString()
        for run in content.runs {
            let intent = run.inlinePresentationIntent ?? []
            var attributes: [NSAttributedString.Key: Any] = [
                .foregroundColor: UIColor.label,
                .font: Self.font(
                    font, bold: intent.contains(.stronglyEmphasized), italic: intent.contains(.emphasized),
                    isCode: intent.contains(.code)
                )
            ]
            if intent.contains(.strikethrough) { attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
            if let link = CitationURLValidator.validatedExternalURL(run.link) { attributes[.link] = link }
            result.append(NSAttributedString(string: String(content[run.range].characters), attributes: attributes))
        }
        return result
    }

    private static func font(_ font: UIFont, bold: Bool = false, italic: Bool = false, isCode: Bool = false) -> UIFont {
        if isCode { return .monospacedSystemFont(ofSize: font.pointSize, weight: bold ? .semibold : .regular) }
        var traits = font.fontDescriptor.symbolicTraits
        if bold { traits.insert(.traitBold) }
        if italic { traits.insert(.traitItalic) }
        guard let descriptor = font.fontDescriptor.withSymbolicTraits(traits) else { return font }
        return UIFont(descriptor: descriptor, size: 0)
    }

    private static func headingFont(_ level: Int) -> UIFont {
        switch level {
        case 1: font(.preferredFont(forTextStyle: .title2), bold: true)
        case 2: font(.preferredFont(forTextStyle: .title3), bold: true)
        case 3: .preferredFont(forTextStyle: .headline)
        default: font(.preferredFont(forTextStyle: .subheadline), bold: true)
        }
    }
}

private extension NSAttributedString.Key {
    static let replyCode = NSAttributedString.Key("librechat.reply.code")
    static let replyQuote = NSAttributedString.Key("librechat.reply.quote")
    static let replyDivider = NSAttributedString.Key("librechat.reply.divider")
}

/// Draws what is behind the letters: the panel of a code block, the bar of a
/// quote and the line of a divider.
private final class ReplyTextLayout: NSLayoutManager {
    static let codePadding: CGFloat = 14

    override func drawBackground(forGlyphRange glyphsToShow: NSRange, at origin: CGPoint) {
        super.drawBackground(forGlyphRange: glyphsToShow, at: origin)
        guard let textStorage, let container = textContainers.first,
              let context = UIGraphicsGetCurrentContext() else { return }
        let shown = characterRange(forGlyphRange: glyphsToShow, actualGlyphRange: nil)
        let everything = NSRange(location: 0, length: textStorage.length)
        for key in [NSAttributedString.Key.replyCode, .replyQuote, .replyDivider] {
            textStorage.enumerateAttribute(key, in: shown) { value, range, _ in
                guard value != nil else { return }
                var block = NSRange()
                _ = textStorage.attribute(key, at: range.location, longestEffectiveRange: &block, in: everything)
                guard let lines = extent(of: block, in: textStorage) else { return }
                let indent = (textStorage.attribute(.paragraphStyle, at: block.location, effectiveRange: nil)
                    as? NSParagraphStyle)?.headIndent ?? 0
                context.saveGState()
                context.translateBy(x: origin.x, y: origin.y)
                switch key {
                case .replyCode:
                    let left = indent - Self.codePadding
                    let panel = CGRect(
                        x: left, y: lines.top - Self.codePadding + 2, width: container.size.width - left,
                        height: lines.bottom - lines.top + 2 * Self.codePadding - 4
                    )
                    context.addPath(CGPath(roundedRect: panel, cornerWidth: 14, cornerHeight: 14, transform: nil))
                    context.setFillColor(UIColor.secondarySystemBackground.cgColor)
                case .replyQuote:
                    // Text that reads from the right has its bar there too.
                    let isRightToLeft = lines.start > container.size.width / 2
                    let bar = CGRect(
                        x: isRightToLeft ? container.size.width - indent + 11 : indent - 14, y: lines.top,
                        width: 3, height: lines.bottom - lines.top
                    )
                    context.addPath(CGPath(roundedRect: bar, cornerWidth: 1.5, cornerHeight: 1.5, transform: nil))
                    context.setFillColor(UIColor.tertiaryLabel.cgColor)
                default:
                    context.addRect(CGRect(
                        x: indent, y: (lines.top + lines.bottom) / 2,
                        width: container.size.width - indent, height: 0.5
                    ))
                    context.setFillColor(UIColor.opaqueSeparator.cgColor)
                }
                context.fillPath()
                context.restoreGState()
            }
        }
    }

    /// From the top of the first letters to the bottom of the last ones,
    /// without the space around the block.
    private func extent(of block: NSRange, in storage: NSTextStorage) -> (top: CGFloat, bottom: CGFloat, start: CGFloat)? {
        let glyphs = glyphRange(forCharacterRange: block, actualCharacterRange: nil)
        guard glyphs.length > 0 else { return nil }
        func baseline(_ glyph: Int) -> CGFloat {
            lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil).minY + location(forGlyphAt: glyph).y
        }
        func font(_ character: Int) -> UIFont? {
            storage.attribute(.font, at: character, effectiveRange: nil) as? UIFont
        }
        let last = NSMaxRange(glyphs) - 1
        return (
            baseline(glyphs.location) - (font(block.location)?.ascender ?? 0),
            baseline(last) - (font(NSMaxRange(block) - 1)?.descender ?? 0),
            location(forGlyphAt: glyphs.location).x
        )
    }
}
