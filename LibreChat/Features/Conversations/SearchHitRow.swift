import LibreChatDomain
import SwiftUI

/// A chat or message that was found, with the words in bold: the title, how
/// long ago it was, and who wrote the piece of text that matched.
struct SearchHitRow: View {
    let title: String
    let date: Date?
    let endpoint: String?
    let model: String?
    var option: ChatTargetOption?
    let message: MessageHit?
    let words: SearchWords
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            EndpointBrandIcon(
                endpoint: option?.target.endpoint ?? endpoint,
                model: option?.target.model ?? model,
                iconURL: option?.iconURL,
                iconEndpoint: option?.iconEndpoint,
                size: 18
            )
            .alignmentGuide(.firstTextBaseline) { $0[.bottom] - 3 }
            .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 3) {
                // The date only stands beside a title that is still whole.
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .firstTextBaseline, spacing: 12) {
                        titleText.lineLimit(1)
                        Spacer(minLength: 0)
                        dateText
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        titleText.lineLimit(dynamicTypeSize.isAccessibilitySize ? 2 : 1)
                        dateText
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if let message {
                    Text(AttributedString("\(message.speaker ?? "You"): ") + marked(message.excerpt))
                        .font(.subheadline)
                        .foregroundStyle(Color.hint)
                        .lineLimit(dynamicTypeSize.isAccessibilitySize ? 4 : 2)
                }
            }
        }
        .padding(.vertical, 4)
        .frame(minHeight: 36)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityHint(message == nil ? "Opens this chat." : "Opens this chat at these words.")
    }

    private var titleText: some View {
        Text(marked(title)).font(.callout)
    }

    @ViewBuilder
    private var dateText: some View {
        if let date {
            Text(date, format: .relative(presentation: .named))
                .font(.caption)
                .foregroundStyle(Color.hint)
                .lineLimit(1)
        }
    }

    private func marked(_ text: String) -> AttributedString {
        words.marked(AttributedString(text)) { piece in
            piece.inlinePresentationIntent = .stronglyEmphasized
            piece.foregroundColor = .primary
        }
    }
}

extension SearchWords {
    func marked(_ text: AttributedString, with change: (inout AttributedSubstring) -> Void) -> AttributedString {
        guard !isEmpty else { return text }
        let plain = String(text.characters)
        var position = text.startIndex
        var reached = plain.startIndex
        let places = ranges(in: plain).map { place in
            let start = text.index(
                position, offsetByCharacters: plain.distance(from: reached, to: place.lowerBound)
            )
            let end = text.index(start, offsetByCharacters: plain.distance(from: place.lowerBound, to: place.upperBound))
            (position, reached) = (end, place.upperBound)
            return start..<end
        }
        var text = text
        for place in places { change(&text[place]) }
        return text
    }
}

extension EnvironmentValues {
    /// Set on the message a search has opened.
    @Entry var foundText: FoundText?
    @Entry var foundPlace: FoundPlace?
}

/// The piece of a message with the most of the words. A reply can have several,
/// between its tools and artifacts, but the chat goes to one place.
struct FoundText: Equatable {
    let messageID: MessageID
    let words: SearchWords
    let text: String

    init?(_ words: SearchWords, in message: ChatMessage) {
        var best: (score: Int, text: String) = (0, "")
        for case let .text(content) in message.content {
            for piece in Self.visiblePieces(of: content, in: message) {
                let score = piece.split(whereSeparator: \.isNewline).map { words.score(in: String($0)) }.max() ?? 0
                if score > best.score, words.score(in: Self.drawn(piece)) > 0 { best = (score, piece) }
            }
        }
        guard best.score > 0 else { return nil }
        messageID = message.id
        self.words = words
        text = best.text
    }

    /// What stands in the chat itself, without the artifacts.
    static func visiblePieces(of content: String, in message: ChatMessage) -> [String] {
        ArtifactParser.parse(messageID: message.id, text: content, startingDocumentOrderIndex: 0)
            .segments.compactMap { if case let .text(piece) = $0 { piece } else { nil } }
    }

    /// The address behind a link is not on the screen, so it cannot be marked.
    /// One written inside code is.
    private static func drawn(_ piece: String) -> String {
        guard piece.contains("]("), let text = try? AttributedString(
            markdown: piece, options: .init(interpretedSyntax: .full)
        ) else { return piece }
        return text.runs[\.presentationIntent].map { String(text[$0.1].characters) }.joined(separator: "\n")
    }
}

extension SearchWords {
    /// Why nothing is marked in a message that search has found. The server also
    /// looks through what is folded away, and finds words with a typing mistake.
    func reasonForNoMark(in message: ChatMessage) -> String {
        func isFound(in text: String) -> Bool { score(in: text) > 0 }
        for case let .reasoning(text) in message.content where isFound(in: text) {
            return "Found in the thoughts of this reply."
        }
        for case let .text(text) in message.content where isFound(in: text) {
            return FoundText.visiblePieces(of: text, in: message).contains(where: isFound)
                ? "Found in the address of a link in this message."
                : "Found in an artifact of this message."
        }
        return "Only a similar word was found in this message."
    }
}

/// Where the place that search found stands. Only a place that is drawn can be
/// scrolled to.
@MainActor
final class FoundPlace {
    struct Spot: Equatable {
        /// What to line up, in the place and in the chat alike: the middle, or
        /// the line with the words in a place longer than the screen.
        let anchor: CGFloat
        /// Where that is now, from the top (0) to the bottom (1) of the chat.
        let position: CGFloat

        /// Near an end of the chat it cannot stand where it should.
        var isInSight: Bool { abs(position - anchor) < 0.05 || (0.1 ... 0.9).contains(position) }
    }

    /// Nil while not drawn.
    var spot: Spot?

    /// With `offset`, that much of the place stands above the chat. The list only
    /// scrolls to whole messages, so this is the one point that is then as far
    /// down in the message as it is in the chat.
    nonisolated static func spot(of place: GeometryProxy, share: CGFloat, offset: CGFloat?) -> Spot? {
        guard let chat = place.bounds(of: .scrollView), chat.height > 0 else { return nil }
        let anchor = offset.map { meetingPoint(height: place.size.height, chat: chat.height, offset: $0) }
            ?? (place.size.height > chat.height / 2 ? share : 0.5)
        return Spot(anchor: anchor, position: (place.size.height * anchor - chat.minY) / chat.height)
    }

    nonisolated static func meetingPoint(height: CGFloat, chat: CGFloat, offset: CGFloat) -> CGFloat {
        let more = height - chat
        return offset / (abs(more) < 1 ? 1 : more)
    }
}

extension SearchWords {
    /// As marked with a pen. Dark enough under white text, light enough under
    /// black text.
    func highlighted(_ text: AttributedString) -> AttributedString {
        marked(text) { $0.backgroundColor = .yellow.opacity(0.4) }
    }
}

extension View {
    func isFoundPlace(_ place: FoundPlace?, share: Double, offset: CGFloat? = nil) -> some View {
        onGeometryChange(for: FoundPlace.Spot?.self) {
            FoundPlace.spot(of: $0, share: share, offset: offset)
        } action: { place?.spot = $0 }
            .onDisappear { place?.spot = nil }
    }
}
