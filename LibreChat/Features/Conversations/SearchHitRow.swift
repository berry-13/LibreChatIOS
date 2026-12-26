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
                let layout = dynamicTypeSize.isAccessibilitySize
                    ? AnyLayout(VStackLayout(alignment: .leading, spacing: 2))
                    : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 12))
                layout {
                    Text(marked(title))
                        .font(.callout)
                        .lineLimit(dynamicTypeSize.isAccessibilitySize ? 2 : 1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if let date {
                        Text(date, format: .relative(presentation: .named))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .layoutPriority(1)
                    }
                }
                if let message {
                    Text(AttributedString("\(message.speaker ?? "You"): ") + marked(message.excerpt))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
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
            let document = ArtifactParser.parse(
                messageID: message.id, text: content, startingDocumentOrderIndex: 0
            )
            for case let .text(piece) in document.segments {
                let score = piece.split(whereSeparator: \.isNewline).map { words.score(in: String($0)) }.max() ?? 0
                if score > best.score { best = (score, piece) }
            }
        }
        guard best.score > 0 else { return nil }
        messageID = message.id
        self.words = words
        text = best.text
    }
}

/// Tells when the place that search found is drawn: only then can the chat
/// scroll to it.
@MainActor
final class FoundPlace {
    private var count = 0
    var isDrawn: Bool { count > 0 }

    func appeared() { count += 1 }
    func disappeared() { count -= 1 }
}

extension SearchWords {
    /// As marked with a pen. Dark enough under white text, light enough under
    /// black text.
    func highlighted(_ text: AttributedString) -> AttributedString {
        marked(text) { $0.backgroundColor = .yellow.opacity(0.4) }
    }
}
