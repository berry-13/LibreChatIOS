import LibreChatDomain
import SwiftUI
import UIKit

/// Verbatim references above a question, including when read from a public link.
/// Keep duplicates in order and leave the full passage available to VoiceOver.
struct QuestionQuotes: View {
    private let passages: [String]

    init?(_ quotes: [String]?) {
        guard let quotes else { return nil }
        let visible = quotes.lazy.filter { !$0.allSatisfy(\.isWhitespace) }.prefix(10)
        guard !visible.isEmpty else { return nil }
        passages = Array(visible)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(passages.indices, id: \.self) { index in
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Image(systemName: "quote.opening")
                        .font(.caption)
                        .accessibilityHidden(true)
                    Text(verbatim: passages[index])
                        .lineLimit(3)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityLabel(Text("Quoted passage"))
                        .accessibilityValue(Text(verbatim: passages[index]))
                }
                .font(.subheadline)
                .foregroundStyle(Color.hint)
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    Color(uiColor: .systemBackground).opacity(0.65),
                    in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                )
            }
        }
    }
}

/// One chat row. Value-input equality (below) lets SwiftUI skip unchanged
/// rows entirely during streaming ticks — LibreChat-web memoizes rows the
/// same way (`MemoizedMultiMessage` field comparators).
struct MessageRow: View, Equatable {
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var isSelectingText = false
    let message: ChatMessage
    let onBranch: ((String) -> Void)?
    let isBranching: Bool
    let isStreaming: Bool
    /// Off when every reply in the chat has the same author.
    let showsAuthor: Bool
    let thinkingTimes: ThinkingTimes
    let onCitationSelected: (CitationSheetSelection) -> Void
    let onArtifactSelected: (ArtifactWorkspaceSelection) -> Void
    let onGeneratedFileSelected: (GeneratedFileSheetSelection) -> Void
    let messageEditSelections: [MessageTextEditSelection]
    let onMessageEditSelected: (MessageTextEditSelection) -> Void
    let promptResubmitSelection: PromptResubmitSelection?
    let onPromptResubmitSelected: (PromptResubmitSelection) -> Void
    let responseRegenerationSelection: ResponseRegenerationSelection?
    let onResponseRegenerationSelected: (ResponseRegenerationSelection) -> Void
    let conversationForkSelection: ConversationForkSelection?
    let onConversationForkSelected: (ConversationForkSelection) -> Void
    let positiveFeedbackSelection: MessageFeedbackSelection?
    let negativeFeedbackSelection: MessageFeedbackSelection?
    let onMessageFeedbackSelected: (MessageFeedbackSelection) -> Void
    let readAloudAction: ReadAloudActionPresentation?
    let onReadAloud: () -> Void
    let onChooseReadAloudVoice: () -> Void
    let allowsArtifactEditing: Bool
    /// Playground mode: write a message into the history after this one.
    let onPlaygroundInsert: (() -> Void)?

    init(
        message: ChatMessage,
        isStreaming: Bool,
        showsAuthor: Bool = true,
        thinkingTimes: ThinkingTimes = ThinkingTimes(),
        onCitationSelected: @escaping (CitationSheetSelection) -> Void,
        onArtifactSelected: @escaping (ArtifactWorkspaceSelection) -> Void,
        onGeneratedFileSelected: @escaping (GeneratedFileSheetSelection) -> Void,
        onBranch: ((String) -> Void)? = nil,
        isBranching: Bool = false,
        messageEditSelections: [MessageTextEditSelection] = [],
        onMessageEditSelected: @escaping (MessageTextEditSelection) -> Void = { _ in },
        promptResubmitSelection: PromptResubmitSelection? = nil,
        onPromptResubmitSelected: @escaping (PromptResubmitSelection) -> Void = { _ in },
        responseRegenerationSelection: ResponseRegenerationSelection? = nil,
        onResponseRegenerationSelected: @escaping (ResponseRegenerationSelection) -> Void = { _ in },
        conversationForkSelection: ConversationForkSelection? = nil,
        onConversationForkSelected: @escaping (ConversationForkSelection) -> Void = { _ in },
        positiveFeedbackSelection: MessageFeedbackSelection? = nil,
        negativeFeedbackSelection: MessageFeedbackSelection? = nil,
        onMessageFeedbackSelected: @escaping (MessageFeedbackSelection) -> Void = { _ in },
        readAloudAction: ReadAloudActionPresentation? = nil,
        onReadAloud: @escaping () -> Void = {},
        onChooseReadAloudVoice: @escaping () -> Void = {},
        allowsArtifactEditing: Bool = true,
        onPlaygroundInsert: (() -> Void)? = nil
    ) {
        self.onBranch = onBranch
        self.isBranching = isBranching
        self.message = message
        self.isStreaming = isStreaming
        self.showsAuthor = showsAuthor
        self.thinkingTimes = thinkingTimes
        self.onCitationSelected = onCitationSelected
        self.onArtifactSelected = onArtifactSelected
        self.onGeneratedFileSelected = onGeneratedFileSelected
        self.messageEditSelections = messageEditSelections
        self.onMessageEditSelected = onMessageEditSelected
        self.promptResubmitSelection = promptResubmitSelection
        self.onPromptResubmitSelected = onPromptResubmitSelected
        self.responseRegenerationSelection = responseRegenerationSelection
        self.onResponseRegenerationSelected = onResponseRegenerationSelected
        self.conversationForkSelection = conversationForkSelection
        self.onConversationForkSelected = onConversationForkSelected
        self.positiveFeedbackSelection = positiveFeedbackSelection
        self.negativeFeedbackSelection = negativeFeedbackSelection
        self.onMessageFeedbackSelected = onMessageFeedbackSelected
        self.readAloudAction = readAloudAction
        self.onReadAloud = onReadAloud
        self.onChooseReadAloudVoice = onChooseReadAloudVoice
        self.allowsArtifactEditing = allowsArtifactEditing
        self.onPlaygroundInsert = onPlaygroundInsert
    }

    private var sourceCollection: CitationSourceCollection {
        CitationSourceCollection(message: message)
    }

    private var isUser: Bool {
        if case .user = message.author { return true }
        return false
    }

    /// Pictures someone sent stand above their text, not inside the bubble.
    private func isSentPicture(_ content: MessageContent) -> Bool {
        guard isUser, case let .file(file) = content else { return false }
        return file.pictureURL != nil
    }

    private var sentPictures: [UploadedFile] {
        guard isUser else { return [] }
        return message.content.compactMap { content in
            guard case let .file(file) = content, file.pictureURL != nil else { return nil }
            return file
        }
    }

    private var isOnlyPictures: Bool {
        isUser && message.content.contains { isSentPicture($0) }
            && message.content.allSatisfy { isSentPicture($0) || $0 == .text("") }
    }

    private var canEditArtifacts: Bool {
        guard allowsArtifactEditing,
              !isStreaming,
              !message.id.rawValue.hasPrefix("local-") else { return false }
        if case .assistant = message.author { return true }
        return false
    }

    var body: some View {
        Group {
            if !message.hasText,
               messageEditSelections.isEmpty,
               promptResubmitSelection == nil,
               responseRegenerationSelection == nil,
               conversationForkSelection == nil,
               positiveFeedbackSelection == nil,
               negativeFeedbackSelection == nil,
               readAloudAction == nil,
               onPlaygroundInsert == nil {
                messageBody
            } else {
                messageBody
                    .contextMenu {
                        // The author moves here when its caption is hidden.
                        Section(isUser ? "" : message.author.displayName) { messageActions() }
                    }
                    .modifier(SpokenActions { messageActions() })
            }
        }
    }

    private func responseHeading(_ agent: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Divider()
            Text(agent).font(.subheadline.weight(.semibold))
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
                .accessibilityAddTraits(.isHeader)
            if let onBranch {
                Button {
                    onBranch(agent)
                } label: {
                    Label("Branch here", systemImage: "arrow.triangle.branch")
                        .fixedSize(horizontal: false, vertical: true)
                }
                .buttonStyle(.bordered)
                .accessibilityHint("Creates a separate response in this chat using only this answer.")
            } else if isBranching {
                ProgressView("Creating branch")
            }
        }
    }

    private func responsePanes(offsets: [Int]) -> some View {
        let sections = message.responseSections
        // Keep mixed or unattributed content in document order. Only two
        // complete agent groups can share a row.
        let columns = horizontalSizeClass == .regular && !dynamicTypeSize.isAccessibilitySize
            && sections.count == 2
            && sections.allSatisfy { section in
                guard let first = section.first else { return false }
                return message.responseAgents[first] != nil
            }
        let layout = columns
            ? AnyLayout(HStackLayout(alignment: .top, spacing: 20))
            : AnyLayout(VStackLayout(alignment: .leading, spacing: 10))
        return layout {
            ForEach(sections, id: \.first) { section in
                VStack(alignment: .leading, spacing: 10) {
                    if let first = section.first, let agent = message.responseAgents[first] {
                        responseHeading(agent)
                    }
                    ForEach(section.filter { !isSentPicture(message.content[$0]) }, id: \.self) { index in
                        MessageContentView(
                            conversationID: message.conversationID,
                            messageID: message.id,
                            content: message.content[index],
                            isActive: isStreaming && index == message.content.count - 1,
                            isReplyArriving: isStreaming,
                            thinkingTimes: thinkingTimes,
                            isOwnMessage: isUser,
                            artifactDocumentOrderOffset: offsets[index],
                            canEditArtifacts: canEditArtifacts,
                            citationAttachments: message.citationAttachments,
                            citationSelectionIDPrefix: "\(message.id.rawValue):\(index)",
                            onCitationSelected: onCitationSelected,
                            onArtifactSelected: onArtifactSelected,
                            onGeneratedFileSelected: onGeneratedFileSelected
                        )
                    }
                }
                .fixedSize(horizontal: false, vertical: !message.responseAgents.isEmpty)
                .frame(maxWidth: message.responseAgents.isEmpty ? nil : .infinity, alignment: .leading)
            }
        }
    }

    private var messageBody: some View {
        HStack(alignment: .top, spacing: 10) {
            if isUser { Spacer(minLength: 44) }

            VStack(alignment: isUser ? .trailing : .leading, spacing: 6) {
                let quotes = isUser ? QuestionQuotes(message.quotes) : nil
                let pictures = sentPictures
                if !pictures.isEmpty { SentPictures(files: pictures) }

                if !isUser, showsAuthor {
                    Text(message.author.displayName)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .accessibilityAddTraits(.isHeader)
                }

                if isStreaming, message.content.allSatisfy({ $0 == .text("") }) {
                    // LibreChat's three-dot thinking indicator.
                    TypingDots()
                        .padding(.horizontal, 2)
                        .padding(.vertical, 8)
                } else if !isOnlyPictures || quotes != nil {
                    let scan = artifactScan
                    VStack(alignment: .leading, spacing: 10) {
                        if let quotes { quotes }
                        responsePanes(offsets: scan.offsets)
                        // Between a finished tool and the next word nothing
                        // else on screen shows that the reply is still going.
                        if isStreaming, case let .tool(call)? = message.content.last, !call.isWorking {
                            TypingDots().padding(.vertical, 4)
                        }
                        if message.wasStoppedByContentFilter && !isStreaming {
                            Label(
                                "This response was stopped by a content filter.",
                                systemImage: "exclamationmark.triangle"
                            )
                            .font(.callout)
                            .foregroundStyle(.orange)
                        }
                        ForEach(
                            message.artifactCatalog.filter { !scan.visibleIdentities.contains($0.identity) },
                            id: \.identity
                        ) { artifact in
                            ArtifactCardView(artifact: artifact) {
                                onArtifactSelected(ArtifactWorkspaceSelection(
                                    conversationID: message.conversationID,
                                    artifact: artifact,
                                    citationAttachments: message.citationAttachments,
                                    canEdit: canEditArtifacts
                                ))
                            }
                        }
                        MessageSourcesControl(
                            collection: sourceCollection,
                            messageID: message.id,
                            onSelect: onCitationSelected
                        )
                        .frame(maxWidth: .infinity, alignment: .leading)
                        if let feedback = message.feedback {
                            Label(
                                feedback.rating == .thumbsUp ? "Marked helpful" : "Marked for improvement",
                                systemImage: feedback.rating == .thumbsUp
                                    ? "hand.thumbsup.fill"
                                    : "hand.thumbsdown.fill"
                            )
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .accessibilityLabel(
                                feedback.rating == .thumbsUp
                                    ? "Feedback: helpful"
                                    : "Feedback: needs improvement"
                            )
                        }
                    }
                    .padding(.horizontal, isUser ? 16 : 2)
                    .padding(.vertical, isUser ? 10 : 2)
                    // ChatGPT thread pattern: user prompts sit in a neutral gray
                    // bubble with a tight tail corner; responses render as plain
                    // editorial text with only a small provenance caption, since
                    // LibreChat threads can mix many models and agents.
                    .background {
                        if isUser {
                            UnevenRoundedRectangle(
                                topLeadingRadius: 20,
                                bottomLeadingRadius: 20,
                                bottomTrailingRadius: 6,
                                topTrailingRadius: 20,
                                style: .continuous
                            )
                            .fill(Color(uiColor: .secondarySystemFill))
                        }
                    }

                    if !isUser, !isStreaming, message.hasText {
                        ReplyActionRow(
                            answer: message.hasAnswer ? { message.answerText } : nil,
                            regenerate: responseRegenerationSelection.map { selection in
                                { onResponseRegenerationSelected(selection) }
                            },
                            readAloud: readAloudAction,
                            onReadAloud: onReadAloud
                        ) {
                            Section(message.author.displayName) { messageActions(besideRow: true) }
                        }
                    }
                }
            }
            .foregroundStyle(Color.primary)
            .frame(
                maxWidth: Self.contentMaxWidth(
                    isUser: isUser,
                    hasWideContent: Self.hasWideContent(message)
                ) ?? .infinity,
                alignment: isUser ? .trailing : .leading
            )

            if !isUser { Spacer(minLength: 0) }
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(
            Self.accessibilityContainerLabel(
                isUser: isUser,
                showsAuthor: showsAuthor,
                authorName: message.author.displayName
            ) ?? ""
        )
        .accessibilityIdentifier("message-\(message.id.rawValue)")
        .sheet(isPresented: $isSelectingText) { SelectTextSheet(message: message) }
    }

    static func accessibilityContainerLabel(
        isUser: Bool,
        showsAuthor: Bool,
        authorName: String
    ) -> String? {
        if isUser { return "You" }
        return showsAuthor ? nil : authorName
    }

    static func hasWideContent(_ message: ChatMessage) -> Bool {
        if !message.responseAgents.isEmpty { return true }
        return message.content.contains { item in
            switch item {
            case .code:
                return true
            case let .text(text):
                return text.contains("```") || text.contains("\n|") || text.hasPrefix("|")
            default:
                return false
            }
        }
    }

    static func contentMaxWidth(isUser: Bool, hasWideContent: Bool) -> CGFloat? {
        if isUser { return 680 }
        return hasWideContent ? nil : 720
    }

    /// `besideRow` leaves out what the row under the reply already shows.
    @ViewBuilder
    private func messageActions(besideRow: Bool = false) -> some View {
        if let onPlaygroundInsert {
            Button(action: onPlaygroundInsert) {
                Label("Add message below", systemImage: "text.badge.plus")
            }
            .accessibilityHint("Writes a user or assistant message into the history after this one.")
            .accessibilityIdentifier("playground-insert-\(message.id.rawValue)")
        }
        if !besideRow, message.hasAnswer {
            Button {
                UIPasteboard.general.string = message.answerText
                UIAccessibility.post(
                    notification: .announcement,
                    argument: "Message copied"
                )
            } label: {
                Label("Copy message", systemImage: "doc.on.doc")
            }
            .accessibilityHint("Copies the answer without the thinking and tool steps.")
            .accessibilityIdentifier("copy-message-\(message.id.rawValue)")
        }
        if message.hasAnswer {
            Button { isSelectingText = true } label: {
                Label("Select text", systemImage: "selection.pin.in.out")
            }
            .accessibilityHint("Opens the message as one text, to select any part of it.")
            .accessibilityIdentifier("select-text-\(message.id.rawValue)")
        }
        if let readAloudAction {
            if !besideRow {
                Button(action: onReadAloud) {
                    Label(readAloudAction.title, systemImage: readAloudAction.systemImage)
                }
                .accessibilityHint(readAloudAction.accessibilityHint)
                .accessibilityIdentifier("read-aloud-action-\(message.id.rawValue)")
            }

            Button(action: onChooseReadAloudVoice) {
                Label("Choose reading voice", systemImage: "waveform.and.person.filled")
            }
            .accessibilityHint("Selects a server-provided voice for future read aloud requests.")
            .accessibilityIdentifier("read-aloud-voice-action-\(message.id.rawValue)")
        }
        ForEach(Array(messageEditSelections.enumerated()), id: \.element.id) { index, selection in
            Button {
                onMessageEditSelected(selection)
            } label: {
                Label(selection.title, systemImage: "pencil")
            }
            .accessibilityHint("Changes saved history without generating a response.")
            .accessibilityIdentifier(
                "message-edit-action-\(message.id.rawValue)-\(index)"
            )
        }
        if let promptResubmitSelection {
            Button {
                onPromptResubmitSelected(promptResubmitSelection)
            } label: {
                Label("Edit and send as new branch", systemImage: "arrow.triangle.branch")
            }
            .accessibilityHint("Keeps the original prompt and replies unchanged.")
            .accessibilityIdentifier(
                "prompt-resubmit-action-\(message.id.rawValue)"
            )
        }
        if !besideRow, let responseRegenerationSelection {
            Button {
                onResponseRegenerationSelected(responseRegenerationSelection)
            } label: {
                Label("Try again", systemImage: "arrow.clockwise")
            }
            .accessibilityHint(
                "Keeps this reply and adds a new one from the model of this chat."
            )
            .accessibilityIdentifier(
                "response-regeneration-action-\(message.id.rawValue)"
            )
        }
        if let conversationForkSelection {
            Button {
                onConversationForkSelected(conversationForkSelection)
            } label: {
                Label("Branch in new chat", systemImage: "arrow.triangle.branch")
            }
            .accessibilityHint(
                "Creates a separate conversation from the selected path and leaves this conversation unchanged."
            )
            .accessibilityIdentifier(
                "conversation-fork-action-\(message.id.rawValue)"
            )
        }
        if message.feedback != nil {
            if let selection = (message.feedback?.rating == .thumbsUp
                ? positiveFeedbackSelection
                : negativeFeedbackSelection) {
                Button {
                    onMessageFeedbackSelected(selection)
                } label: {
                    Label(
                        "Edit feedback",
                        systemImage: message.feedback?.rating == .thumbsUp
                            ? "hand.thumbsup.fill"
                            : "hand.thumbsdown.fill"
                    )
                }
                .accessibilityHint("Reviews or clears feedback saved for this response.")
                .accessibilityIdentifier("message-feedback-edit-\(message.id.rawValue)")
            }
        } else {
            if let positiveFeedbackSelection {
                Button {
                    onMessageFeedbackSelected(positiveFeedbackSelection)
                } label: {
                    Label("Mark as helpful", systemImage: "hand.thumbsup")
                }
                .accessibilityHint("Opens a review before saving positive feedback.")
                .accessibilityIdentifier("message-feedback-positive-\(message.id.rawValue)")
            }
            if let negativeFeedbackSelection {
                Button {
                    onMessageFeedbackSelected(negativeFeedbackSelection)
                } label: {
                    Label("Needs improvement", systemImage: "hand.thumbsdown")
                }
                .accessibilityHint("Opens a review before saving negative feedback.")
                .accessibilityIdentifier("message-feedback-negative-\(message.id.rawValue)")
            }
        }
    }

    /// One linear pass over the message's text segments producing, for each
    /// content index, the artifact document-order offset that starts there,
    /// plus every identity already rendered by structured content. The old
    /// per-index re-parsing was quadratic per row per render.
    private var artifactScan: (offsets: [Int], visibleIdentities: Set<ArtifactIdentity>) {
        var offsets = [Int]()
        offsets.reserveCapacity(message.content.count)
        var visibleIdentities = Set<ArtifactIdentity>()
        var nextDocumentOrderIndex = 0
        for content in message.content {
            offsets.append(nextDocumentOrderIndex)
            guard case let .text(text) = content else { continue }
            let document = ArtifactParser.parse(
                messageID: message.id,
                text: text,
                startingDocumentOrderIndex: nextDocumentOrderIndex
            )
            visibleIdentities.formUnion(document.artifacts.map(\.identity))
            nextDocumentOrderIndex = document.nextDocumentOrderIndex
        }
        return (offsets, visibleIdentities)
    }
}

/// Value-input equality excluding action closures: they only route sheet
/// presentations, so equal value inputs render identically and the body can
/// be skipped even though the caller recreates its closures every render.
extension MessageRow {
    nonisolated static func == (lhs: MessageRow, rhs: MessageRow) -> Bool {
        lhs.message == rhs.message
            && (lhs.onBranch == nil) == (rhs.onBranch == nil)
            && lhs.isBranching == rhs.isBranching
            && lhs.isStreaming == rhs.isStreaming
            && lhs.showsAuthor == rhs.showsAuthor
            && lhs.thinkingTimes == rhs.thinkingTimes
            && lhs.messageEditSelections == rhs.messageEditSelections
            && lhs.promptResubmitSelection == rhs.promptResubmitSelection
            && lhs.responseRegenerationSelection == rhs.responseRegenerationSelection
            && lhs.conversationForkSelection == rhs.conversationForkSelection
            && lhs.positiveFeedbackSelection == rhs.positiveFeedbackSelection
            && lhs.negativeFeedbackSelection == rhs.negativeFeedbackSelection
            && lhs.readAloudAction == rhs.readAloudAction
            && lhs.allowsArtifactEditing == rhs.allowsArtifactEditing
            // Closures are not comparable; whether the action exists is what
            // the context menu depends on.
            && (lhs.onPlaygroundInsert == nil) == (rhs.onPlaygroundInsert == nil)
    }
}

/// LibreChat's animated three-dot "thinking" indicator. Reduce Motion gets
/// static dots.
private struct TypingDots: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isAnimating = false

    var body: some View {
        HStack(spacing: 5) {
            ForEach(0..<3, id: \.self) { index in
                Circle()
                    .fill(Color.secondary)
                    .frame(width: 7, height: 7)
                    .opacity(isAnimating ? 0.35 : 1)
                    .animation(
                        reduceMotion
                            ? nil
                            : .easeInOut(duration: 0.55)
                                .repeatForever(autoreverses: true)
                                .delay(Double(index) * 0.18),
                        value: isAnimating
                    )
            }
        }
        .onAppear { isAnimating = true }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Thinking")
    }
}

struct MessageContentView: View {
    let conversationID: ConversationID
    let messageID: MessageID
    let content: MessageContent
    /// The part a running reply is working on right now.
    let isActive: Bool
    /// Several tools can run at once, so each goes by its own status.
    let isReplyArriving: Bool
    let thinkingTimes: ThinkingTimes
    let isOwnMessage: Bool
    let artifactDocumentOrderOffset: Int
    let canEditArtifacts: Bool
    let citationAttachments: [CitationAttachment]
    let citationSelectionIDPrefix: String
    let onCitationSelected: (CitationSheetSelection) -> Void
    let onArtifactSelected: (ArtifactWorkspaceSelection) -> Void
    let onGeneratedFileSelected: (GeneratedFileSheetSelection) -> Void

    init(
        conversationID: ConversationID = ConversationID(rawValue: "presentation-conversation"),
        messageID: MessageID = MessageID(rawValue: "presentation-message"),
        content: MessageContent,
        isActive: Bool = false,
        isReplyArriving: Bool = false,
        thinkingTimes: ThinkingTimes = ThinkingTimes(),
        isOwnMessage: Bool = false,
        artifactDocumentOrderOffset: Int = 0,
        canEditArtifacts: Bool = false,
        citationAttachments: [CitationAttachment] = [],
        citationSelectionIDPrefix: String = "message-content",
        onCitationSelected: @escaping (CitationSheetSelection) -> Void = { _ in },
        onArtifactSelected: @escaping (ArtifactWorkspaceSelection) -> Void = { _ in },
        onGeneratedFileSelected: @escaping (GeneratedFileSheetSelection) -> Void = { _ in }
    ) {
        self.conversationID = conversationID
        self.messageID = messageID
        self.content = content
        self.isActive = isActive
        self.isReplyArriving = isReplyArriving
        self.thinkingTimes = thinkingTimes
        self.isOwnMessage = isOwnMessage
        self.artifactDocumentOrderOffset = artifactDocumentOrderOffset
        self.canEditArtifacts = canEditArtifacts
        self.citationAttachments = citationAttachments
        self.citationSelectionIDPrefix = citationSelectionIDPrefix
        self.onCitationSelected = onCitationSelected
        self.onArtifactSelected = onArtifactSelected
        self.onGeneratedFileSelected = onGeneratedFileSelected
    }

    private func thoughtTitle(_ text: String) -> String {
        guard let seconds = thinkingTimes.seconds(for: text) else { return "Thoughts" }
        let time = Duration.seconds(seconds).formatted(.units(allowed: [.minutes, .seconds], width: .wide))
        return "Thought for \(time)"
    }

    var body: some View {
        switch content {
        case let .text(text):
            ArtifactDocumentView(
                conversationID: conversationID,
                messageID: messageID,
                text: text,
                documentOrderOffset: artifactDocumentOrderOffset,
                canEdit: canEditArtifacts,
                isArriving: isActive,
                isOwnMessage: isOwnMessage,
                citationAttachments: citationAttachments,
                citationSelectionIDPrefix: citationSelectionIDPrefix,
                onCitationSelected: onCitationSelected,
                onArtifactSelected: onArtifactSelected
            )
        case let .reasoning(text):
            ReplyStepDisclosure(
                title: isActive ? "Thinking" : thoughtTitle(text),
                state: isActive ? .working : .done,
                systemImage: "lightbulb",
                runningSince: isActive ? thinkingTimes.startedAt : nil
            ) {
                plainBlocks(text).font(.callout).foregroundStyle(.secondary)
            }
        case let .summary(summary):
            DisclosureGroup(summary.isInProgress ? "Summarizing…" : "Summary") {
                VStack(alignment: .leading, spacing: 6) {
                    plainBlocks(summary.text)
                    let details = [summary.provider, summary.model].compactMap { $0 }.joined(separator: " · ")
                    if !details.isEmpty || summary.tokenCount != nil {
                        Text([details, summary.tokenCount.map { "\($0) tokens" }]
                            .compactMap { $0?.isEmpty == false ? $0 : nil }
                            .joined(separator: " · "))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        case let .code(code):
            CodeBlock(language: code.language, code: code.code)
        case let .image(url, alternativeText):
            MessagePicture(url: url, name: alternativeText ?? "attached image")
        case let .video(url, alternativeText):
            // Model-controlled destinations must be web links: custom
            // schemes (tel:, facetime:, installed-app handlers) never fire.
            if isWebURL(url) {
                Link(destination: url) {
                    Label(alternativeText ?? "Open video", systemImage: "play.rectangle.fill")
                }
                .accessibilityLabel(alternativeText ?? "Open attached video")
            } else {
                Label("Unsupported video link", systemImage: "link.badge.plus")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        case let .audio(url, transcript):
            // Model-controlled destinations must be web links: custom
            // schemes (tel:, facetime:, installed-app handlers) never fire.
            if isWebURL(url) {
                VStack(alignment: .leading, spacing: 4) {
                    Link(destination: url) {
                        Label("Open audio", systemImage: "waveform")
                    }
                    if let transcript, !transcript.isEmpty {
                        Text(transcript).font(.caption).foregroundStyle(.secondary)
                    }
                }
            } else {
                Label("Unsupported audio link", systemImage: "link.badge.plus")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        case let .file(file):
            if let url = file.pictureURL {
                MessagePicture(url: url, name: file.filename, size: file.pictureSize)
            } else {
                Label {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(file.filename).lineLimit(2)
                        if let bytes = file.bytes {
                            Text(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                } icon: {
                    Image(systemName: "doc.fill")
                }
                .accessibilityLabel("Attached file \(file.filename)")
            }
        case let .generatedFile(file):
            GeneratedFileCardView(file: file) {
                onGeneratedFileSelected(GeneratedFileSheetSelection(file: file))
            }
        case let .tool(call):
            if let presentation = SubagentTracePresentation(call: call) {
                SubagentTraceCard(presentation: presentation)
            } else {
                let isWorking = isReplyArriving && call.isWorking
                ReplyStepDisclosure(
                    title: isWorking ? "Running \(call.displayName)" : "Ran \(call.displayName)",
                    state: isWorking ? .working : (call.status == .failed ? .failed : .done),
                    systemImage: "wrench.and.screwdriver"
                ) {
                    VStack(alignment: .leading, spacing: 6) {
                        if let summary = call.summary, !summary.isEmpty {
                            Text(summary).textSelection(.enabled)
                        }
                        if let input = call.input, !input.isEmpty {
                            Text("Input").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                            Text(input).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                        }
                        if let output = call.output, !output.isEmpty, output != call.summary {
                            Text("Output").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                            Text(output).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                        }
                        if let authorizationURL = call.authorizationURL {
                            Link("Authenticate", destination: authorizationURL)
                        }
                    }
                }
            }
        case let .activity(activity):
            Label {
                VStack(alignment: .leading, spacing: 2) {
                    Text(activity.label)
                    if let status = activity.status, !status.isEmpty {
                        Text(status).font(.caption).foregroundStyle(.secondary)
                    }
                }
            } icon: {
                if activity.isPending {
                    ProgressView().controlSize(.small)
                } else {
                    Image(systemName: "bolt.horizontal.circle")
                }
            }
            .accessibilityLabel("Activity: \(activity.label)")
        case let .error(error):
            Label {
                VStack(alignment: .leading, spacing: 2) {
                    // Like every ProblemLabel: only the symbol is red.
                    Text(error.message)
                    if error.isRecoverable {
                        Text("It may still be possible to continue it.").font(.caption)
                    }
                }
            } icon: {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.red)
            }
            .accessibilityLabel("Error: \(error.message)")
        case let .toolReference(reference):
            Label(reference, systemImage: "wrench.and.screwdriver")
                .font(.callout)
        case let .mcpApp(resource):
            MCPAppCard(resource: resource)
        case let .unsupported(kind):
            Label("Unsupported content: \(kind)", systemImage: "questionmark.square.dashed")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    /// Thoughts and summaries have no sources, but the same blocks.
    private func plainBlocks(_ text: String) -> some View {
        CitationTextView(
            text: text, attachments: [], selectionIDPrefix: citationSelectionIDPrefix, isArriving: isActive, onSelect: { _ in }
        )
    }
}

/// A message image that loads through the app's bounded fetch: declared-
/// length and streaming byte caps, then a pixel-limited decode — an
/// unbounded `AsyncImage` could exhaust bandwidth or memory on a hostile
/// or oversized source.
/// Model-controlled media destinations must be ordinary web links:
/// custom schemes (tel:, facetime:, installed-app handlers) never fire.
private func isWebURL(_ url: URL) -> Bool {
    guard let scheme = url.scheme?.lowercased() else { return false }
    return scheme == "https" || scheme == "http"
}

/// Unlike a menu these are built with every row, so only for people whose
/// device offers them.
private struct SpokenActions<Actions: View>: ViewModifier {
    @Environment(\.accessibilityVoiceOverEnabled) private var isVoiceOverOn
    @Environment(\.accessibilitySwitchControlEnabled) private var isSwitchControlOn
    @ViewBuilder let actions: () -> Actions

    func body(content: Content) -> some View {
        if isVoiceOverOn || isSwitchControlOn {
            content.accessibilityActions { actions() }
        } else {
            content
        }
    }
}
