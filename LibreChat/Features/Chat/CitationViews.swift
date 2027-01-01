import LibreChatDomain
import SwiftUI

struct CitationSheetSelection: Identifiable, Equatable, Hashable, Sendable {
    let id: String
    let title: String
    let references: [CitationReference]
}

enum CitationURLValidator {
    static func validatedExternalURL(_ url: URL?) -> URL? {
        guard let url,
              let scheme = url.scheme?.lowercased(),
              scheme == "https" || scheme == "http",
              url.host != nil else { return nil }
        return url
    }
}

struct CitationSourceCollection: Equatable, Sendable {
    let references: [CitationReference]

    init(message: ChatMessage) {
        let catalog = CitationSourceCatalog(attachments: message.citationAttachments)
        var references: [CitationReference] = []

        for content in message.content {
            guard case let .text(text) = content else { continue }
            let resolution = CitationMarkerResolver.resolve(text, sources: catalog)
            references.append(contentsOf: resolution.citations.map(\.reference))
        }

        for turn in catalog.webSearchByTurn.keys.sorted() {
            guard let data = catalog.webSearchByTurn[turn] else { continue }
            references.append(contentsOf: data.organic)
            references.append(contentsOf: data.topStories)
            references.append(contentsOf: data.images)
            references.append(contentsOf: data.videos)
            references.append(contentsOf: data.references)
        }

        for turn in catalog.fileSearchByTurn.keys.sorted() {
            references.append(contentsOf: catalog.displayFileSources(forTurn: turn))
        }

        self.references = Self.deduplicated(references)
    }

    var fileCount: Int {
        references.count { $0.type == .file }
    }

    func selection(messageID: MessageID) -> CitationSheetSelection? {
        guard !references.isEmpty else { return nil }
        return CitationSheetSelection(
            id: "\(messageID.rawValue):all-sources",
            title: "Sources",
            references: references
        )
    }

    static func deduplicated(_ references: [CitationReference]) -> [CitationReference] {
        var seen: Set<String> = []
        return references.filter { reference in
            let identity: String
            if let fileID = reference.fileID, !fileID.isEmpty {
                identity = "file:\(fileID)"
            } else if let url = CitationURLValidator.validatedExternalURL(reference.link) {
                identity = "url:\(url.absoluteString)"
            } else {
                identity = [
                    reference.type.rawValue,
                    reference.title ?? "",
                    reference.attribution ?? "",
                    reference.snippet ?? ""
                ].joined(separator: "|")
            }
            return seen.insert(identity).inserted
        }
    }
}

struct CitationTextView: View {
    let text: String
    let attachments: [CitationAttachment]
    let selectionIDPrefix: String
    /// More text is coming, so an unfinished end is held back or closed.
    var isArriving = false
    /// A person's own line breaks are kept where they typed them.
    var keepsLineBreaks = false
    let onSelect: (CitationSheetSelection) -> Void
    @Environment(\.foundText) private var foundText

    var body: some View {
        let presentation = CitationTextPresentation.cached(
            text: isArriving ? ArrivingMarkdown.drawable(text) : text,
            attachments: attachments,
            selectionIDPrefix: selectionIDPrefix,
            keepsLineBreaks: keepsLineBreaks,
            remembers: !isArriving
        )
        ReplyBlocksView(
            blocks: presentation.blocks,
            limitsProseWidth: !keepsLineBreaks,
            found: foundText.flatMap { $0.text == text ? FoundPath(to: $0.words, in: presentation.blocks) : nil }
        )
            .environment(\.openURL, OpenURLAction { url in
                if url.scheme == CitationTextPresentation.selectionScheme {
                    guard let indexText = url.pathComponents.last,
                          let index = Int(indexText),
                          let selection = presentation.selections[index] else {
                        return .discarded
                    }
                    onSelect(selection)
                    return .handled
                }
                guard CitationURLValidator.validatedExternalURL(url) != nil else {
                    return .discarded
                }
                return .systemAction
            })
    }
}

struct MessageSourcesControl: View {
    let collection: CitationSourceCollection
    let messageID: MessageID
    let onSelect: (CitationSheetSelection) -> Void

    var body: some View {
        if let selection = collection.selection(messageID: messageID) {
            Button {
                onSelect(selection)
            } label: {
                HStack(spacing: 5) {
                    Label("Sources", systemImage: "link")
                    Text("\(collection.references.count)")
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                    if collection.fileCount > 0 {
                        Text("· \(collection.fileCount) \(collection.fileCount == 1 ? "file" : "files")")
                            .foregroundStyle(.secondary)
                    }
                }
                .font(.caption)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .accessibilityLabel(accessibilityLabel)
            .accessibilityHint("Opens source details")
            .accessibilityIdentifier("message-sources")
        }
    }

    private var accessibilityLabel: String {
        let sourceLabel = "\(collection.references.count) \(collection.references.count == 1 ? "source" : "sources")"
        guard collection.fileCount > 0 else { return "Sources, \(sourceLabel)" }
        let fileLabel = "\(collection.fileCount) \(collection.fileCount == 1 ? "file source" : "file sources")"
        return "Sources, \(sourceLabel), including \(fileLabel)"
    }
}

struct CitationSourceSheet: View {
    @Environment(\.dismiss) private var dismiss
    let selection: CitationSheetSelection

    var body: some View {
        NavigationStack {
            List {
                ForEach(Array(selection.references.enumerated()), id: \.offset) { index, reference in
                    CitationSourceRow(reference: reference, number: index + 1)
                }
            }
            .navigationTitle(selection.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }
}

private struct CitationSourceRow: View {
    let reference: CitationReference
    let number: Int

    private var title: String {
        reference.fileName
            ?? reference.title
            ?? reference.attribution
            ?? (reference.type == .file ? "File source" : "Source")
    }

    private var domain: String? {
        guard let host = CitationURLValidator.validatedExternalURL(reference.link)?.host else { return nil }
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: reference.type == .file ? "doc.text" : "link")
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                Text(title)
                    .font(.headline)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            if let attribution = reference.attribution, attribution != title {
                Text(attribution)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            } else if let domain, domain != title {
                Text(domain)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }

            if reference.type == .file {
                FileSourceMetadata(reference: reference)
            }

            if let snippet = reference.snippet, !snippet.isEmpty {
                Text(snippet)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }

            if reference.type != .file,
               let url = CitationURLValidator.validatedExternalURL(reference.link) {
                Link(destination: url) {
                    Label("Open source", systemImage: "arrow.up.right.square")
                }
                .accessibilityHint("Opens in your default browser")
            }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Source \(number): \(title)")
    }
}

private struct FileSourceMetadata: View {
    let reference: CitationReference

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            if let pages = reference.pages, !pages.isEmpty {
                Text("Pages \(pages.map(String.init).joined(separator: ", "))")
            }
            if let relevance = reference.relevance, relevance > 0 {
                Text("Relevance \(relevance, format: .percent.precision(.fractionLength(0)))")
            }
            Text("The server does not offer a preview of this file.")
        }
        .font(.caption)
        .foregroundStyle(.secondary)
    }
}

struct CitationTextPresentation {
    static let selectionScheme = "librechat-citation"

    let blocks: [ReplyBlock]
    let selections: [Int: CitationSheetSelection]

    init(text: String, attachments: [CitationAttachment], selectionIDPrefix: String, keepsLineBreaks: Bool = false) {
        let resolution = CitationMarkerResolver.resolve(
            text,
            sources: CitationSourceCatalog(attachments: attachments)
        )
        var markdownSource = ""
        var fallbackText = AttributedString()
        var selections: [Int: CitationSheetSelection] = [:]
        var selectionIndex = 0
        var sourceNumber = 1

        for segment in resolution.renderSegments {
            switch segment {
            case let .text(value):
                markdownSource.append(value)
                fallbackText.append(AttributedString(value))
            case let .citation(token):
                let references = CitationSourceCollection.deduplicated(token.anchors.map(\.reference))
                guard !references.isEmpty else { continue }
                let numbers = Array(sourceNumber..<(sourceNumber + references.count))
                sourceNumber += references.count
                let numberText = numbers.map(String.init).joined(separator: ",")
                let label = "[\(numberText)]"
                let selectionURL = URL(string: "\(Self.selectionScheme)://select/\(selectionIndex)")!
                markdownSource.append("\u{202F}[\\[\(numberText)\\]](\(selectionURL.absoluteString))")
                var tokenText = AttributedString("\u{202F}\(label)")
                tokenText.link = selectionURL
                fallbackText.append(tokenText)
                selections[selectionIndex] = CitationSheetSelection(
                    id: "\(selectionIDPrefix):\(selectionIndex)",
                    title: references.count == 1 ? "Source" : "Sources",
                    references: references
                )
                selectionIndex += 1
            }
        }

        var attributed = (try? AttributedString(
            markdown: markdownSource,
            options: .init(interpretedSyntax: .full)
        )) ?? fallbackText
        // The app's tint is black, so colour alone does not show a link.
        for (link, range) in attributed.runs[\.link] where link != nil && link?.scheme != Self.selectionScheme {
            attributed[range].underlineStyle = .single
        }
        blocks = ReplyBlock.blocks(from: keepsLineBreaks ? Self.keepingLineBreaks(in: attributed) : attributed)
        self.selections = selections
    }

    /// Markdown turns a single line break into a space.
    private static func keepingLineBreaks(in text: AttributedString) -> AttributedString {
        text.runs.reduce(into: AttributedString()) { result, run in
            var piece = AttributedString(text[run.range])
            if run.inlinePresentationIntent?.contains(.softBreak) == true {
                piece = AttributedString("\n")
                piece.presentationIntent = run.presentationIntent
            }
            result.append(piece)
        }
    }

    // MARK: - Remembered texts

    /// Scrolling back through a long chat draws the same texts again.
    private nonisolated(unsafe) static let cache: NSCache<Key, Box> = {
        let cache = NSCache<Key, Box>()
        cache.totalCostLimit = 48 * 1_024 * 1_024
        return cache
    }()

    static func cached(
        text: String, attachments: [CitationAttachment], selectionIDPrefix: String,
        keepsLineBreaks: Bool, remembers: Bool
    ) -> CitationTextPresentation {
        let key = Key(
            text: text, attachments: attachments, selectionIDPrefix: selectionIDPrefix, keepsLineBreaks: keepsLineBreaks
        )
        if let box = cache.object(forKey: key) { return box.value }
        let presentation = CitationTextPresentation(
            text: text, attachments: attachments, selectionIDPrefix: selectionIDPrefix, keepsLineBreaks: keepsLineBreaks
        )
        if remembers { cache.setObject(Box(presentation), forKey: key, cost: text.utf16.count) }
        return presentation
    }

    private final class Key: NSObject {
        private struct Value: Hashable {
            let text: String
            let attachments: [CitationAttachment]
            let selectionIDPrefix: String
            let keepsLineBreaks: Bool
        }

        private let value: Value

        init(text: String, attachments: [CitationAttachment], selectionIDPrefix: String, keepsLineBreaks: Bool) {
            value = Value(
                text: text, attachments: attachments, selectionIDPrefix: selectionIDPrefix, keepsLineBreaks: keepsLineBreaks
            )
        }

        override var hash: Int { value.text.hashValue }
        override func isEqual(_ object: Any?) -> Bool { (object as? Key)?.value == value }
    }

    /// NSCache requires class values.
    private final class Box {
        let value: CitationTextPresentation
        init(_ value: CitationTextPresentation) { self.value = value }
    }
}
