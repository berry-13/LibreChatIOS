import LibreChatDomain
@testable import LibreChat
import XCTest

final class CitationPresentationTests: XCTestCase {
    func testPresentationParsesMarkdownOnceAcrossInlineCitation() throws {
        let messageID = MessageID(rawValue: "message")
        let reference = CitationReference(
            type: .search,
            title: "Example",
            link: try XCTUnwrap(URL(string: "https://example.com/source")),
            attribution: "example.com",
            raw: .object([:])
        )
        let attachment = CitationAttachment(
            identity: CitationAttachmentIdentity(messageID: messageID, toolCallID: "tool", name: "search"),
            payload: .webSearch(WebSearchCitationData(
                turn: 0,
                organic: [reference],
                raw: .object([:])
            ))
        )

        let presentation = CitationTextPresentation(
            text: "**Important \u{E202}turn0search0 fact**",
            attachments: [attachment],
            selectionIDPrefix: "message:0"
        )

        guard case let .paragraph(text)? = presentation.blocks.first?.kind else { return XCTFail("Expected a paragraph") }
        XCTAssertEqual(presentation.blocks.count, 1)
        XCTAssertEqual(String(text.characters), "Important \u{202F}[1] fact")
        XCTAssertEqual(presentation.selections[0]?.references, [reference])
        XCTAssertEqual(text.runs.compactMap(\.link).map(\.scheme), [CitationTextPresentation.selectionScheme])
    }

    func testReplyIsSplitIntoBlocks() {
        XCTAssertEqual(outline("""
        ## Title
        Two lines
        in one paragraph.

        3. Third
           ```python
           print("a  b")

           print("c")
           ```
        4. Fourth
           - Inner

        > Quoted
        > - In a quote

        | Name | Cost |
        | :-- | --: |
        | Tea | 2 |
        | Water |

        ---
        """), [
            "h2 Title",
            "p Two lines in one paragraph.",
            "3. [p Third | code(python) print(\"a  b\")\n\nprint(\"c\")]",
            "4. [p Fourth | • [p Inner]]",
            "quote [p Quoted | • [p In a quote]]",
            "table leading,trailing: Name,Cost / Tea,2 / Water,",
            "divider"
        ])
        XCTAssertEqual(outline("One\nTwo", keepsLineBreaks: true), ["p One\nTwo"])
    }

    func testArrivingTextIsDrawnAsWhatItBecomes() {
        XCTAssertEqual(arriving("Intro\n-"), ["p Intro"])
        XCTAssertEqual(arriving("Intro\n\n| Name | Co"), ["p Intro"])
        XCTAssertEqual(arriving("Intro\n\n| Name | Cost |\n| --- | -"), ["p Intro"])
        XCTAssertEqual(arriving("| Name | Cost |\n| --- | --- |\n| Tea"), ["table leading,leading: Name,Cost / Tea,"])
        XCTAssertEqual(arriving("```swift\nlet a = 2 ** b"), ["code(swift) let a = 2 ** b"])
        XCTAssertEqual(arriving("Take **good sho"), ["p Take good sho"])
        XCTAssertEqual(arriving("Run `ls -"), ["p Run ls -"])
    }

    /// Sizes from before would cut off the letters of a larger text.
    func testATableIsMeasuredAgainOnlyWhenItsTextStyleChanges() {
        let sizes = ReplyTableSizes()
        func height(widestColumn: CGFloat, isBold: Bool = false, measures: CGFloat) -> CGFloat {
            sizes.sizes(for: .init(widestColumn: widestColumn, isBold: isBold)) {
                .init(columns: [100], rows: [measures])
            }.rows[0]
        }
        XCTAssertEqual(height(widestColumn: 220, measures: 40), 40)
        XCTAssertEqual(height(widestColumn: 220, measures: 99), 40)
        XCTAssertEqual(height(widestColumn: 300, measures: 60), 60)
        XCTAssertEqual(height(widestColumn: 300, isBold: true, measures: 62), 62)
    }

    func testCodeIsColouredOnlyWhereItsLanguageIsKnown() {
        XCTAssertEqual(colours("x = 3.5  # it's \"half\"", "python"), ["number 3.5", "comment # it's \"half\""])
        XCTAssertEqual(colours("print(f\"é # {x}\")\nreturn", "py"), ["text \"é # {x}\"", "keyword return"])
        XCTAssertEqual(colours("echo $# don't", "bash"), [])
        XCTAssertEqual(colours("SELECT 'a\\'b' -- all", "sql"), ["keyword SELECT", "text 'a\\'b'", "comment -- all"])
        XCTAssertEqual(colours("let s = `a\n${b}", "ts"), ["keyword let", "text `a\n${b}"], "Still arriving")
        XCTAssertEqual(colours("fn f<'a>(x: &'a str)", "rust"), ["keyword fn", "keyword str"])
        for language in [nil, "text", "brainfuck"] {
            XCTAssertEqual(CodeColors.colored("if 1 # x", language: language), AttributedString("if 1 # x"))
        }
        XCTAssertEqual(String(CodeColors.colored("let é = \"ü\" // ß", language: "swift").characters), "let é = \"ü\" // ß")
    }

    private func colours(_ code: String, _ language: String) -> [String] {
        let bytes = Array(code.utf8)
        return CodeColors.tokens(in: bytes, language: CodeLanguage(name: language)!).map {
            "\($0.kind) \(String(decoding: bytes[$0.range], as: UTF8.self))"
        }
    }

    private func arriving(_ text: String) -> [String] { outline(ArrivingMarkdown.drawable(text)) }

    private func outline(_ text: String, keepsLineBreaks: Bool = false) -> [String] {
        CitationTextPresentation(
            text: text, attachments: [], selectionIDPrefix: "test", keepsLineBreaks: keepsLineBreaks
        ).blocks.flatMap(outline)
    }

    private func outline(_ block: ReplyBlock) -> [String] {
        func joined(_ blocks: [ReplyBlock]) -> String { blocks.flatMap(outline).joined(separator: " | ") }
        switch block.kind {
        case let .paragraph(text): return ["p \(String(text.characters))"]
        case let .heading(level, text): return ["h\(level) \(String(text.characters))"]
        case let .code(language, code): return ["code(\(language ?? "")) \(code)"]
        case let .quote(blocks): return ["quote [\(joined(blocks))]"]
        case let .list(items): return items.map { "\($0.marker) [\(joined($0.blocks))]" }
        case let .table(table):
            let rows = table.rows.map { $0.map { String($0.characters) }.joined(separator: ",") }
            return ["table \(table.columns.map { "\($0)" }.joined(separator: ",")): \(rows.joined(separator: " / "))"]
        case .divider: return ["divider"]
        }
    }

    func testSourceCollectionIncludesFullWebDirectoryAndFileMetadata() throws {
        let messageID = MessageID(rawValue: "message")
        let conversationID = ConversationID(rawValue: "conversation")
        let cited = reference(type: .search, title: "Cited", url: "https://example.com/cited")
        let story = reference(type: .news, title: "Story", url: "https://news.example/story")
        let related = reference(type: .ref, title: "Related", url: "https://example.com/related")
        let file = CitationReference(
            type: .file,
            title: "Guide.pdf",
            link: URL(string: "#file-file-1"),
            fileID: "file-1",
            fileName: "Guide.pdf",
            pages: [2, 4],
            relevance: 0.91,
            raw: .object([:])
        )
        let attachments = [
            CitationAttachment(
                identity: CitationAttachmentIdentity(messageID: messageID, toolCallID: "web", name: "web"),
                payload: .webSearch(WebSearchCitationData(
                    turn: 0,
                    organic: [cited],
                    topStories: [story],
                    references: [related],
                    raw: .object([:])
                ))
            ),
            CitationAttachment(
                identity: CitationAttachmentIdentity(messageID: messageID, toolCallID: "file", name: "file"),
                payload: .fileSearch(FileSearchCitationData(
                    sources: [file],
                    raw: .object([:])
                ))
            )
        ]
        let message = ChatMessage(
            id: messageID,
            conversationID: conversationID,
            content: [.text("Answer\u{E202}turn0search0")],
            author: .assistant(name: "Assistant"),
            citationAttachments: attachments
        )

        let collection = CitationSourceCollection(message: message)

        XCTAssertEqual(collection.references.map(\.title), ["Cited", "Story", "Related", "Guide.pdf"])
        XCTAssertEqual(collection.fileCount, 1)
        XCTAssertEqual(collection.references.last?.pages, [2, 4])
        XCTAssertEqual(collection.references.last?.relevance, 0.91)
        XCTAssertNil(CitationURLValidator.validatedExternalURL(collection.references.last?.link))
        XCTAssertFalse(message.plainText.unicodeScalars.contains { 0xE200...0xE206 ~= $0.value })
    }

    func testExternalURLValidationRejectsUnsafeSchemes() throws {
        XCTAssertNotNil(CitationURLValidator.validatedExternalURL(
            try XCTUnwrap(URL(string: "https://example.com"))
        ))
        XCTAssertNil(CitationURLValidator.validatedExternalURL(URL(string: "javascript:alert(1)")))
        XCTAssertNil(CitationURLValidator.validatedExternalURL(URL(string: "#file-file-1")))
        XCTAssertNil(CitationURLValidator.validatedExternalURL(URL(string: "file:///tmp/source")))
    }

    private func reference(type: CitationReferenceType, title: String, url: String) -> CitationReference {
        CitationReference(
            type: type,
            title: title,
            link: URL(string: url),
            raw: .object([:])
        )
    }

    func testCopyTakesOnlyTheAnswer() {
        func answer(_ content: [MessageContent]) -> String? {
            let reply = ChatMessage(
                id: MessageID(rawValue: "reply"), conversationID: ConversationID(rawValue: "chat"),
                content: content, author: .assistant(name: "Model")
            )
            return reply.hasAnswer ? reply.answerText : nil
        }
        let search = MessageContent.tool(ToolCall(id: "call", name: "web_search", status: .completed, summary: "Searched"))

        XCTAssertEqual(answer([.reasoning("Hm."), .text("First."), search, .text("Second.")]), "First.\n\nSecond.")
        XCTAssertNil(answer([.reasoning("Hm."), search, .text("\n")]), "Nothing to copy without an answer")
    }

    @MainActor
    func testSelectedTextReadsLikeTheReply() {
        let reply = ChatMessage(
            id: MessageID(rawValue: "reply"), conversationID: ConversationID(rawValue: "chat"),
            content: [.reasoning("Hm."), .text("""
            ## Plan

            1. **Go** early
               - Bring `water`

            | Item | Cost |
            | --- | ---: |
            | Hotel | €110 |

            > Book now.

            ```python
            x = 1

            y = 2
            ```
            """)],
            author: .assistant(name: "Model")
        )
        func text(width: CGFloat) -> String { ReplyText.attributed(reply.selectableBlocks, width: width).string }
        let end = "Book now.\nx = 1\n\ny = 2"

        XCTAssertEqual(text(width: 600), "Plan\n1.\tGo early\n•\tBring water\nItem\tCost\nHotel\t€110\n" + end)
        XCTAssertEqual(
            text(width: 40), "Plan\n1.\tGo early\n•\tBring water\nItem: Hotel\nCost: €110\n" + end,
            "Without room for columns each value names its own"
        )
    }

    func testThinkingTimeCountsOnlyWhatWasSeenFromTheStart() {
        let start = Date(timeIntervalSince1970: 100)
        var times = ThinkingTimes()
        times.update(from: [.text("")], to: [.reasoning("Let me")], isFinal: false, now: start)
        XCTAssertEqual(times.startedAt, start)
        times.update(from: [.reasoning("Let me")], to: [.reasoning("Let me see.\n"), .text("Yes")], isFinal: false, now: start + 12)
        XCTAssertNil(times.startedAt)
        XCTAssertEqual(times.seconds(for: "Let me see."), 12, "The saved reply has the same words, trimmed")

        var joined = ThinkingTimes()
        joined.update(from: [.reasoning("Already")], to: [.reasoning("Already on it")], isFinal: false, now: start)
        XCTAssertNil(joined.startedAt)
    }
}
