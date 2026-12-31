import DesignKit
import LibreChatDomain
import SwiftUI
import XCTest
@testable import LibreChat

final class GenerationActivityProjectionTests: XCTestCase {
    func testAccessibilityAnnouncementStateDeduplicatesUntilCleared() {
        var state = AccessibilityAnnouncementState()

        XCTAssertEqual(state.announcement(for: "Connection failed"), "Connection failed")
        XCTAssertNil(state.announcement(for: "Connection failed"))
        XCTAssertEqual(state.announcement(for: "A different error"), "A different error")
        XCTAssertNil(state.announcement(for: nil))
        XCTAssertEqual(state.announcement(for: "Connection failed"), "Connection failed")
    }

    func testAccessibilityAnnouncementStateSuppressesInactiveWithoutConsumingMessage() {
        var state = AccessibilityAnnouncementState()

        XCTAssertNil(state.announcement(for: "New reply started", isActive: false))
        XCTAssertEqual(state.announcement(for: "New reply started", isActive: true), "New reply started")
        XCTAssertNil(state.announcement(for: "New reply started", isActive: true))
        XCTAssertNil(state.announcement(for: nil, isActive: false))
        XCTAssertEqual(state.announcement(for: "New reply started", isActive: true), "New reply started")
    }

    @MainActor
    func testLiveSceneActivitySuppressesPostAwaitAnnouncementWhenLockedMidRequest() async {
        let activity = LiveSceneActivity(isActive: true)
        var spoken: [String] = []
        var resumeRequest: CheckedContinuation<Void, Never>?

        let asyncTask = Task { @MainActor in
            await withCheckedContinuation { continuation in
                resumeRequest = continuation
            }
            AccessibilityAnnouncement.post("New reply started", isActive: activity.isActive) {
                spoken.append($0)
            }
        }

        while resumeRequest == nil { await Task.yield() }
        // App locks while the request is in flight.
        activity.isActive = false
        resumeRequest?.resume()
        await asyncTask.value

        XCTAssertTrue(spoken.isEmpty, "An async completion must read live scene activity and stay silent after a mid-flight lock.")

        activity.isActive = true
        AccessibilityAnnouncement.post("New reply started", isActive: activity.isActive) {
            spoken.append($0)
        }
        XCTAssertEqual(spoken, ["New reply started"])
    }

    @MainActor
    func testVoiceOverSpeakerAndStepStateAccessibilityHelpers() {
        XCTAssertEqual(
            MessageRow.accessibilityContainerLabel(isUser: true, showsAuthor: false, authorName: "You"),
            "You"
        )
        XCTAssertEqual(
            MessageRow.accessibilityContainerLabel(isUser: true, showsAuthor: true, authorName: "You"),
            "You"
        )
        XCTAssertEqual(
            MessageRow.accessibilityContainerLabel(isUser: false, showsAuthor: false, authorName: "gpt-5.2"),
            "gpt-5.2"
        )
        XCTAssertNil(
            MessageRow.accessibilityContainerLabel(isUser: false, showsAuthor: true, authorName: "gpt-5.2")
        )
        XCTAssertEqual(
            ReplyStepDisclosure<EmptyView>.accessibilityValue(for: .failed, isExpanded: false),
            "Failed, collapsed"
        )
        XCTAssertEqual(
            ReplyStepDisclosure<EmptyView>.accessibilityValue(for: .failed, isExpanded: true),
            "Failed, expanded"
        )
        XCTAssertEqual(
            ReplyStepDisclosure<EmptyView>.accessibilityValue(for: .done, isExpanded: false),
            "Collapsed"
        )
    }

    @MainActor
    func testIPadToolbarHidesDuplicateNewChatButtonOnlyWhenRegularSidebarIsVisible() {
        XCTAssertFalse(ChatToolbarLayout.showsDetailNewChatButton(
            isLocalDraft: false,
            horizontalSizeClass: .regular,
            sidebarVisible: true
        ))
        XCTAssertTrue(ChatToolbarLayout.showsDetailNewChatButton(
            isLocalDraft: false,
            horizontalSizeClass: .regular,
            sidebarVisible: false
        ))
        XCTAssertTrue(ChatToolbarLayout.showsDetailNewChatButton(
            isLocalDraft: false,
            horizontalSizeClass: .compact,
            sidebarVisible: true
        ))
        XCTAssertFalse(ChatToolbarLayout.showsDetailNewChatButton(
            isLocalDraft: true,
            horizontalSizeClass: .regular,
            sidebarVisible: false
        ))
        XCTAssertTrue(ChatToolbarLayout.isSidebarVisible(for: .automatic, measuredVisible: true))
        XCTAssertFalse(ChatToolbarLayout.isSidebarVisible(for: .automatic, measuredVisible: false))
        XCTAssertFalse(ChatToolbarLayout.isSidebarVisible(for: .detailOnly, measuredVisible: true))
        XCTAssertEqual(ChatToolbarLayout.toggledSidebarVisibility(from: .automatic, measuredVisible: true), .detailOnly)
        XCTAssertEqual(ChatToolbarLayout.toggledSidebarVisibility(from: .automatic, measuredVisible: false), .all)
        XCTAssertEqual(ChatToolbarLayout.toggledSidebarVisibility(from: .all, measuredVisible: true), .detailOnly)
        XCTAssertEqual(ChatToolbarLayout.toggledSidebarVisibility(from: .detailOnly, measuredVisible: false), .all)
    }

    @MainActor
    func testWideReplyWidthExpandsCodeTablesAndComparisonsWhileKeepingProseAndUserBubblesCalm() {
        let prose = ChatMessage(
            id: MessageID(rawValue: "m1"),
            conversationID: ConversationID(rawValue: "c1"),
            content: [.text("A normal prose reply.")],
            author: .assistant(name: "Assistant")
        )
        let table = ChatMessage(
            id: MessageID(rawValue: "m2"),
            conversationID: ConversationID(rawValue: "c1"),
            content: [.text("Summary:\n| Name | Value |\n| --- | --- |\n| A | 1 |")],
            author: .assistant(name: "Assistant")
        )
        let code = ChatMessage(
            id: MessageID(rawValue: "m3"),
            conversationID: ConversationID(rawValue: "c1"),
            content: [.text("```swift\nprint(1)\n```")],
            author: .assistant(name: "Assistant")
        )

        XCTAssertFalse(MessageRow.hasWideContent(prose))
        XCTAssertEqual(MessageRow.contentMaxWidth(isUser: false, hasWideContent: false), 720)
        XCTAssertEqual(MessageRow.contentMaxWidth(isUser: true, hasWideContent: true), 680)
        XCTAssertTrue(MessageRow.hasWideContent(table))
        XCTAssertTrue(MessageRow.hasWideContent(code))
        XCTAssertNil(MessageRow.contentMaxWidth(isUser: false, hasWideContent: true))
    }

    func testPendingInteractionAccessibilityProjectionIsPrivacyBoundedAndPayloadSensitive() {
        let first = PendingInteraction.userQuestion(UserQuestion(
            id: "question",
            prompt: "Private prompt one",
            options: []
        ))
        let changed = PendingInteraction.userQuestion(UserQuestion(
            id: "question",
            prompt: "Private prompt two",
            options: []
        ))

        let firstPresentation = PendingInteractionAccessibilityPresentation(
            handle: handle,
            interaction: first
        )
        let unchangedPresentation = PendingInteractionAccessibilityPresentation(
            handle: handle,
            interaction: first
        )
        let changedPresentation = PendingInteractionAccessibilityPresentation(
            handle: handle,
            interaction: changed
        )

        XCTAssertEqual(firstPresentation.identity, unchangedPresentation.identity)
        XCTAssertNotEqual(firstPresentation.identity, changedPresentation.identity)
        XCTAssertEqual(
            firstPresentation.announcement,
            "LibreChat needs your answer. Review the question."
        )
        XCTAssertFalse(firstPresentation.announcement.contains("Private prompt"))
    }

    func testProjectionIsGroupedStableAndDoesNotExposeRawReasoningOrToolPayloads() throws {
        let snapshot = GenerationSnapshot(
            handle: handle,
            state: .streaming,
            reasoning: "private chain of thought",
            runSteps: [
                RunStep(id: "shared", label: "Plan response", isComplete: true)
            ],
            toolCalls: [
                ToolCall(
                    id: "shared",
                    name: "Search workspace",
                    status: .running,
                    summary: "Reviewing matching files",
                    duration: 1.6,
                    input: "secret tool input",
                    output: "secret tool output",
                    progress: 0.5
                )
            ],
            activities: [
                MessageActivityContent(
                    id: "shared",
                    label: "Researcher is working",
                    status: "running",
                    isPending: true
                )
            ],
            usage: TokenUsage(inputTokens: 120, outputTokens: nil),
            contextUsage: ContextUsage(remainingTokens: 9_000)
        )

        let presentation = GenerationActivityProjection(snapshot: snapshot).presentation
        let items = presentation.items

        XCTAssertEqual(presentation.phase, .working)
        // Server run-steps are deliberately not projected; the response text
        // is the surface and tools/agent phases carry progress.
        XCTAssertEqual(presentation.groups.map(\.title), ["Activity", "Tools", "Reasoning"])
        XCTAssertEqual(Set(items.map(\.id)).count, items.count)
        XCTAssertTrue(items.contains(where: { $0.id == "activity:shared" }))
        XCTAssertFalse(items.contains(where: { $0.id.hasPrefix("step:") }))
        XCTAssertTrue(items.contains(where: { $0.id == "tool:shared" }))
        XCTAssertEqual(presentation.tokenSummary, "120 input tokens")
        XCTAssertEqual(presentation.contextSummary, "Context: 9000 remaining")

        let visibleText = items
            .flatMap { [$0.title, $0.detail ?? ""] }
            .joined(separator: " ")
        XCTAssertFalse(visibleText.contains("private chain of thought"))
        XCTAssertFalse(visibleText.contains("secret tool input"))
        XCTAssertFalse(visibleText.contains("secret tool output"))
        XCTAssertTrue(visibleText.contains("Detailed model reasoning is not displayed"))
    }

    func testToolAndActivityStatesMapToFiniteUserFacingVocabulary() throws {
        let snapshot = GenerationSnapshot(
            handle: handle,
            state: .completed,
            toolCalls: [
                ToolCall(id: "approval", name: "Publish", status: .awaitingApproval),
                ToolCall(id: "failed", name: "Fetch", status: .failed, progress: .nan)
            ],
            activities: [
                MessageActivityContent(
                    id: "opaque",
                    label: "Agent update",
                    status: "provider_internal_73",
                    isPending: false
                )
            ]
        )

        let items = GenerationActivityProjection(snapshot: snapshot).presentation.items

        XCTAssertEqual(items.first(where: { $0.id == "tool:approval" })?.state, .attention)
        XCTAssertEqual(items.first(where: { $0.id == "tool:failed" })?.state, .failed)
        XCTAssertNil(items.first(where: { $0.id == "tool:failed" })?.progress)
        XCTAssertEqual(items.first(where: { $0.id == "activity:opaque" })?.state, .informational)
        XCTAssertFalse(items.compactMap(\.detail).contains("provider_internal_73"))
    }

    func testDirectionsRetainOwnershipStateWithoutExposingIdentifiers() throws {
        let applied = SteerEvent(id: "server-applied", text: "Use the release branch")
        let pending = PendingSteer(
            id: "server-pending",
            clientSteerID: "client-pending",
            text: "Check tests"
        )
        let recoverable = PendingSteer(
            id: "server-recoverable",
            clientSteerID: "client-recoverable",
            text: "Include migration notes"
        )
        let snapshot = GenerationSnapshot(
            handle: handle,
            state: .reconciling,
            appliedSteers: [applied],
            pendingSteers: [pending],
            recoverableSteers: [recoverable]
        )

        let presentation = GenerationActivityProjection(snapshot: snapshot).presentation
        let directions = try XCTUnwrap(presentation.groups.first(where: { $0.id == "directions" }))

        XCTAssertEqual(directions.items.map(\.state), [.completed, .pending, .attention])
        XCTAssertEqual(
            directions.items.map(\.title),
            ["Instruction used", "Instruction waiting", "Instruction not used yet"]
        )
        let rendered = directions.items
            .flatMap { [$0.title, $0.detail ?? ""] }
            .joined(separator: " ")
        XCTAssertFalse(rendered.contains("server-applied"))
        XCTAssertFalse(rendered.contains("client-pending"))
    }

    func testGenerationStatesHaveTruthfulSemanticPhases() {
        let interaction = PendingInteraction.userQuestion(UserQuestion(
            id: "question",
            prompt: "Continue?",
            options: []
        ))
        let states: [(GenerationState, GenerationActivityPhase)] = [
            (.starting, .starting),
            (.streaming, .working),
            (.awaitingApproval(interaction), .needsAttention),
            (.stopping, .stopping),
            (.reconnecting(attempt: 2), .reconnecting),
            (.reconciling, .reconciling),
            (.superseded, .superseded),
            (.completed, .completed),
            (.aborted, .stopped),
            (.failed(GenerationFailure(code: "failed", message: "Failed", isRecoverable: true)), .failed)
        ]

        for (state, expected) in states {
            let snapshot = GenerationSnapshot(handle: handle, state: state)
            XCTAssertEqual(GenerationActivityProjection(snapshot: snapshot).presentation.phase, expected)
        }
    }

    func testStreamingTextAndHiddenPayloadChurnDoNotInvalidateActivitySubtree() {
        let first = GenerationSnapshot(
            handle: handle,
            state: .streaming,
            response: ChatMessage(
                id: MessageID(rawValue: "assistant"),
                conversationID: handle.conversationID,
                content: [.text("First token")],
                author: .assistant(name: "Assistant")
            ),
            reasoning: "first private delta",
            toolCalls: [
                ToolCall(
                    id: "tool",
                    name: "Search",
                    status: .running,
                    summary: "Searching",
                    input: "first private input",
                    output: "first private output"
                )
            ]
        )
        let second = GenerationSnapshot(
            handle: handle,
            state: .streaming,
            response: ChatMessage(
                id: MessageID(rawValue: "assistant"),
                conversationID: handle.conversationID,
                content: [.text("A much longer streamed answer")],
                author: .assistant(name: "Assistant")
            ),
            reasoning: "different private delta",
            toolCalls: [
                ToolCall(
                    id: "tool",
                    name: "Search",
                    status: .running,
                    summary: "Searching",
                    input: "different private input",
                    output: "different private output"
                )
            ]
        )

        XCTAssertEqual(
            GenerationActivitySource(snapshot: first),
            GenerationActivitySource(snapshot: second)
        )
    }

    /// An empty row at the end of the chat made the list measure for ever.
    func testNoRowIsShownWhileTheReplyItselfShowsTheProgress() {
        func shows(_ state: GenerationState, replyShowsProgress: Bool = false) -> Bool {
            GenerationActivityView.showsSomething(
                for: GenerationSnapshot(handle: handle, state: state), replyShowsProgress: replyShowsProgress
            )
        }
        XCTAssertFalse(shows(.streaming))
        XCTAssertFalse(shows(.completed))
        XCTAssertFalse(shows(.starting, replyShowsProgress: true))
        XCTAssertTrue(shows(.starting))
    }

    func testSubagentWorkUsesDedicatedSemanticGroupWithoutIdentifiersOrPayloads() throws {
        let snapshot = GenerationSnapshot(
            handle: handle,
            state: .streaming,
            activities: [
                MessageActivityContent(
                    id: "subagent:private-tool-call",
                    label: "Private provider label",
                    status: "run_step",
                    isPending: true,
                    agentID: "private-agent-id",
                    subagent: SubagentActivityMetadata(
                        phase: .runningStep,
                        typeLabel: "private-agent-type",
                        toolNames: ["Search", "Calculator", "Files", "Fourth tool"],
                        hasProducedText: true,
                        hasProducedReasoning: true
                    )
                )
            ]
        )

        let presentation = GenerationActivityProjection(snapshot: snapshot).presentation
        let agents = try XCTUnwrap(presentation.groups.first(where: { $0.id == "agents" }))
        let item = try XCTUnwrap(agents.items.first)

        XCTAssertNil(presentation.groups.first(where: { $0.id == "activities" }))
        XCTAssertEqual(agents.title, "Agents")
        XCTAssertEqual(item.title, "Agent working")
        XCTAssertEqual(item.state, .running)
        XCTAssertEqual(item.detail, "Tools: Search, Calculator, Files and 1 more")
        let visible = [item.title, item.detail ?? ""].joined(separator: " ")
        XCTAssertFalse(visible.contains("private-tool-call"))
        XCTAssertFalse(visible.contains("private-agent-id"))
        XCTAssertFalse(visible.contains("private-agent-type"))
        XCTAssertFalse(visible.contains("Private provider label"))
    }

    func testSubagentPhasesUseFiniteTruthfulPresentationStates() {
        let cases: [(SubagentActivityPhase, String, GenerationActivityItemState)] = [
            (.started, "Agent started", .running),
            (.runningStep, "Agent working", .running),
            (.updatingStep, "Agent working", .running),
            (.completedStep, "Agent completed a step", .running),
            (.writing, "Agent preparing a response", .running),
            (.reasoning, "Agent planning", .running),
            (.completed, "Agent finished", .completed),
            (.failed, "Agent failed", .failed),
            (.unknown, "Agent activity", .informational)
        ]

        for (phase, title, state) in cases {
            let snapshot = GenerationSnapshot(
                handle: handle,
                state: .streaming,
                activities: [
                    MessageActivityContent(
                        id: "subagent:one",
                        label: "Ignored raw label",
                        status: "provider-private",
                        subagent: SubagentActivityMetadata(phase: phase)
                    )
                ]
            )
            let item = GenerationActivityProjection(snapshot: snapshot).presentation.items.first
            XCTAssertEqual(item?.title, title)
            XCTAssertEqual(item?.state, state)
        }
    }

    func testPersistedSubagentTracePresentationExcludesPrivateToolPayloadsAndIdentifiers() throws {
        let call = ToolCall(
            id: "private-server-tool-call-id",
            name: "private raw subagent tool name",
            status: .completed,
            summary: "private nested transcript",
            input: "private nested arguments",
            output: "private nested output",
            authorizationURL: URL(string: "https://private.invalid/authorize?secret=value"),
            subagentTrace: SubagentTraceSummary(
                toolNames: ["Search", "Files"],
                hasResponseText: true,
                hasReasoning: true
            )
        )

        let presentation = try XCTUnwrap(SubagentTracePresentation(call: call))

        XCTAssertEqual(presentation.title, "Agent task")
        XCTAssertEqual(presentation.state, .completed)
        XCTAssertEqual(presentation.toolNames, ["Search", "Files"])
        XCTAssertEqual(
            presentation.accessibilityValue,
            "Completed, Produced a response, Reasoning details hidden, 2 tools"
        )
        let exposed = ([presentation.title, presentation.accessibilityValue] + presentation.toolNames)
            .joined(separator: " ")
        for secret in [
            call.id,
            call.name,
            call.summary,
            call.input,
            call.output,
            call.authorizationURL?.absoluteString
        ].compactMap({ $0 }) {
            XCTAssertFalse(exposed.contains(secret))
        }
    }

    func testPersistedSubagentTraceStatesAreFiniteAndProgressCanProveCompletion() throws {
        let cases: [(ToolCall.Status, Double?, SubagentTracePresentation.State)] = [
            (.pending, nil, .queued),
            (.running, nil, .working),
            (.running, 0.99, .working),
            (.running, 1, .completed),
            (.running, .infinity, .working),
            (.awaitingApproval, nil, .needsAttention),
            (.completed, nil, .completed),
            (.failed, nil, .failed)
        ]

        for (status, progress, expected) in cases {
            let presentation = try XCTUnwrap(SubagentTracePresentation(call: ToolCall(
                id: "ignored",
                name: "ignored",
                status: status,
                progress: progress,
                subagentTrace: SubagentTraceSummary()
            )))
            XCTAssertEqual(presentation.state, expected)
        }
    }

    func testPersistedSubagentToolNamesAreSanitizedDeduplicatedAndBounded() throws {
        let longName = String(repeating: "x", count: 90)
        let presentation = try XCTUnwrap(SubagentTracePresentation(call: ToolCall(
            id: "ignored",
            name: "ignored",
            status: .completed,
            subagentTrace: SubagentTraceSummary(
                toolNames: [
                    "  Search\nworkspace\u{0000}  ",
                    "Search workspace",
                    longName,
                    "Two", "Three", "Four", "Five", "Six", "Seven", "Eight", "Nine"
                ]
            )
        )))

        XCTAssertEqual(presentation.toolNames.count, 8)
        XCTAssertEqual(presentation.toolNames.first, "Search workspace")
        XCTAssertEqual(presentation.toolNames[1].count, 80)
        XCTAssertTrue(presentation.toolNames[1].hasSuffix("…"))
        XCTAssertEqual(presentation.omittedToolCount, 2)
        XCTAssertEqual(presentation.accessibilityValue, "Completed, 10 tools")
        XCTAssertFalse(presentation.toolNames.joined().contains("\n"))
        XCTAssertFalse(presentation.toolNames.joined().contains("\u{0000}"))
    }

    func testOrdinaryToolCallDoesNotUseSubagentTracePresentation() {
        XCTAssertNil(SubagentTracePresentation(call: ToolCall(
            id: "tool",
            name: "Search",
            status: .completed,
            summary: "Normal tool summary"
        )))
    }

    private var handle: GenerationHandle {
        GenerationHandle(
            profileID: ServerProfileID(rawValue: "11111111-1111-1111-1111-111111111111"),
            accountID: AccountID(rawValue: "account"),
            clientRequestID: UUID(uuidString: "22222222-2222-2222-2222-222222222222")!,
            streamID: "stream",
            conversationID: ConversationID(rawValue: "conversation"),
            generationCreatedAt: 1_720_000_000_000,
            protocolVersion: 2
        )
    }
}
