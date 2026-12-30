@testable import LibreChat
import SwiftUI
import XCTest

final class ChatScrollFollowTests: XCTestCase {
    func testInitialPositioningRunsOnlyOnceAcrossWorkspaceNavigationReturn() {
        var state = ChatInitialPositioningState()

        XCTAssertTrue(state.beginInitialPositioningIfNeeded())
        XCTAssertFalse(state.beginInitialPositioningIfNeeded())
    }

    func testExplicitMessageFocusConsumesInitialPositioning() {
        var state = ChatInitialPositioningState()

        state.recordExplicitFocus()

        XCTAssertFalse(state.beginInitialPositioningIfNeeded())
    }

    func testUserInteractionSuspendsFollowingImmediatelyInsideAutomaticTolerance() {
        var state = stateAtBottom()

        state.beginUserInteraction()
        state.updateBottomOffset(520)

        XCTAssertFalse(state.isFollowingBottom)
        XCTAssertFalse(state.shouldFollowContent)
    }

    func testEndingInteractionAwayFromBottomKeepsFollowingSuspended() {
        var state = stateAtBottom()

        state.beginUserInteraction()
        state.updateBottomOffset(520)
        state.endUserInteraction()

        XCTAssertFalse(state.isUserInteracting)
        XCTAssertFalse(state.isFollowingBottom)
    }

    func testEndingInteractionAtBottomRestoresFollowing() {
        var state = stateAtBottom()

        state.beginUserInteraction()
        state.updateBottomOffset(505)
        state.endUserInteraction()

        XCTAssertTrue(state.isFollowingBottom)
        XCTAssertTrue(state.shouldFollowContent)
    }

    func testAutomaticGrowthToleranceDoesNotDetachStreamingContent() {
        var state = stateAtBottom()

        state.updateBottomOffset(580)

        XCTAssertTrue(state.shouldFollowContent)
    }

    func testTheLineSomeoneWasReadingComesBackToTheTop() {
        for (height, offset) in [(1_200.0, 300.0), (1_200, 1_100), (100, 40)] as [(CGFloat, CGFloat)] {
            let point = FoundPlace.meetingPoint(height: height, chat: 400, offset: offset)
            // Where the top of the message is once both points meet.
            XCTAssertEqual(point * 400 - point * height, -offset, accuracy: 0.001)
        }
    }

    func testScrollGeometryDistanceSuspendsFollowingAwayFromBottom() {
        var state = stateAtBottom()

        state.updateDistanceFromBottom(500)

        XCTAssertFalse(state.shouldFollowContent)
    }

    func testScrollGeometryDistanceRestoresFollowingAtBottom() {
        var state = stateAtBottom()
        state.updateDistanceFromBottom(500)

        state.updateDistanceFromBottom(0)

        XCTAssertTrue(state.shouldFollowContent)
    }

    func testFollowRequestRestoresSuspendedState() {
        var state = stateAtBottom()
        state.beginUserInteraction()
        state.updateBottomOffset(800)
        state.endUserInteraction()

        state.requestFollowBottom()

        XCTAssertTrue(state.shouldFollowContent)
    }

    func testExternalFocusSuspendsAutomaticBottomFollowing() {
        var state = stateAtBottom()

        state.suspendFollowing()
        state.updateBottomOffset(500)

        XCTAssertFalse(state.isUserInteracting)
        XCTAssertFalse(state.isFollowingBottom)
        XCTAssertFalse(state.shouldFollowContent)
    }

    @MainActor
    func testFocusIsLeftOnceTheChatHasOpenedThereOrThePersonHasScrolled() {
        let controller = ChatScrollFollowController()
        XCTAssertFalse(controller.hasLeftFocus(1))
        controller.holdFocus(1)
        XCTAssertFalse(controller.hasLeftFocus(1))
        controller.beginUserInteraction()
        XCTAssertTrue(controller.hasLeftFocus(1))
        controller.holdFocus(2)
        XCTAssertFalse(controller.hasLeftFocus(1))
        controller.releaseFocus()
        XCTAssertTrue(controller.hasLeftFocus(2))
    }

    private func stateAtBottom() -> ChatScrollFollowState {
        var state = ChatScrollFollowState()
        state.updateViewportHeight(500)
        state.updateBottomOffset(500)
        return state
    }
}

@MainActor
final class ChatScrollFollowControllerTests: XCTestCase {
    func testFrameRateTelemetryNeverEmitsWhileFollowingIsStable() {
        let controller = ChatScrollFollowController()
        var emissions = 0
        controller.onFollowStateChanged = { _ in emissions += 1 }
        controller.updateViewportHeight(500)

        // Every frame of an at-bottom scroll updates the distance.
        for distance in [0, 3, 8, 20, 40, 12, 0, 5] {
            controller.updateDistanceFromBottom(CGFloat(distance))
        }

        XCTAssertEqual(emissions, 0)
    }

    func testLeavingAndReturningToBottomEmitsExactlyOneFlipEach() {
        let controller = ChatScrollFollowController()
        var recorded: [Bool] = []
        controller.onFollowStateChanged = { following in recorded.append(following) }
        controller.updateViewportHeight(500)

        controller.beginUserInteraction()
        controller.updateDistanceFromBottom(800)
        controller.endUserInteraction()
        controller.updateDistanceFromBottom(900)
        controller.updateDistanceFromBottom(700)
        controller.updateDistanceFromBottom(0)
        controller.updateDistanceFromBottom(2)

        XCTAssertEqual(recorded, [false, true])
        XCTAssertTrue(controller.shouldFollowContent)
    }

    @MainActor
    func testTheEndBlockStartsAtTheSameMessageWhileTheChatGrows() {
        let tail = ChatTail()
        let long: (Int) -> Int = { $0.isMultiple(of: 2) ? 40 : 1_200 }
        XCTAssertEqual(tail.start(of: 160, canMove: true, length: long), 158)
        XCTAssertEqual(tail.start(of: 164, canMove: true, length: long), 158)
        XCTAssertEqual(tail.start(of: 180, canMove: false, length: long), 158, "Nothing moves while someone reads further up")
        XCTAssertEqual(tail.start(of: 180, canMove: true, length: long), 178)
        XCTAssertEqual(tail.start(of: 240, canMove: false, length: long), 238, "A whole chat never becomes one row")
        XCTAssertEqual(tail.start(of: 239, canMove: false, length: long), 237, "Another version of the chat can be shorter")
        XCTAssertEqual(tail.start(of: 2, canMove: true, length: long), 0)
        XCTAssertEqual(tail.start(of: 8, canMove: true, length: long), 0)
    }

    @MainActor
    func testShortMessagesAtTheEndFillTheScreenTogether() {
        XCTAssertEqual(ChatTail().start(of: 160, canMove: true) { $0 >= 154 ? 20 : 900 }, 153)
        XCTAssertEqual(ChatTail().start(of: 160, canMove: true) { _ in 5 }, 148)
        XCTAssertEqual(ChatTail().start(of: 3, canMove: true) { _ in 5 }, 0)
    }

    func testAListThatIsMuchShorterForAMomentKeepsItsHeight() {
        let known = KnownHeight()
        XCTAssertEqual(known.height(for: 150_000, width: 360, rows: 160, at: 1), 150_000)
        XCTAssertEqual(known.height(for: 120_000, width: 360, rows: 160, at: 2), 120_000, "At the end it follows")

        known.setDistanceFromBottom(60_000)
        XCTAssertEqual(known.height(for: 150_000, width: 360, rows: 160, at: 3), 150_000)
        XCTAssertEqual(known.height(for: 120_000, width: 360, rows: 160, at: 4), 150_000)
        XCTAssertEqual(known.height(for: 149_000, width: 360, rows: 160, at: 4.05), 149_000)
        XCTAssertEqual(known.height(for: 120_000, width: 360, rows: 160, at: 5), 149_000)
        XCTAssertEqual(known.height(for: 120_000, width: 360, rows: 160, at: 5.3), 120_000, "Still that short later")
        XCTAssertEqual(known.height(for: 90_000, width: 700, rows: 160, at: 6), 90_000, "Another width")
        XCTAssertEqual(known.height(for: 20_000, width: 700, rows: 12, at: 6), 20_000, "Another version of the chat")
    }

    func testAListThatWasTooLongAtTheEndOfThePageGoesBackAtOnce() {
        let known = KnownHeight()
        XCTAssertEqual(known.height(for: 172_900, width: 360, rows: 160, at: 1), 172_900)
        known.setDistanceFromBottom(190)
        XCTAssertEqual(known.height(for: 180_200, width: 360, rows: 160, at: 1.1), 180_200)
        known.setDistanceFromBottom(7_300)
        XCTAssertEqual(known.height(for: 180_200, width: 360, rows: 160, at: 1.15), 180_200)
        XCTAssertEqual(known.height(for: 172_950, width: 360, rows: 160, at: 1.2), 172_950)
        XCTAssertEqual(known.height(for: 140_000, width: 360, rows: 160, at: 1.3), 172_950, "Only back, not further")
    }

    func testAListDoesNotEndAboveWhatIsOnTheScreen() {
        let known = KnownHeight()
        XCTAssertEqual(known.height(for: 172_600, width: 360, rows: 160, at: 1), 172_600)
        known.setDistanceFromBottom(1_200)
        XCTAssertEqual(known.height(for: 145_500, width: 360, rows: 160, at: 2), 172_600)
        XCTAssertEqual(known.height(for: 145_500, width: 360, rows: 160, at: 2.3), 172_600, "The page is further down")
        XCTAssertEqual(known.height(for: 171_100, width: 360, rows: 160, at: 2.6), 171_100)
        XCTAssertEqual(known.height(for: 145_500, width: 360, rows: 160, at: 3), 171_100)
        XCTAssertEqual(known.height(for: 145_500, width: 360, rows: 160, at: 5.1), 145_500, "Still that short much later")
    }

    @MainActor
    func testAListGetsShorterWhenSomethingLongIsFoldedAwayWhileReading() async throws {
        let known = KnownHeight()
        var shown: CGFloat = 0
        func page(_ height: CGFloat) -> some View {
            ScrollView {
                SteadyHeight(known: known, rows: 1) { Color.gray.frame(height: height) }
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { shown = $0 }
            }
        }
        let host = UIHostingController(rootView: page(9_000))
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 360, height: 700))
        window.rootViewController = host
        window.isHidden = false
        host.view.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(shown, 9_000)

        known.setDistanceFromBottom(8_300)
        host.rootView = page(4_000)
        for _ in 0..<40 where shown != 4_000 { try await Task.sleep(for: .milliseconds(100)) }
        XCTAssertEqual(shown, 4_000, "No empty room stays below")
    }

    @MainActor
    func testTheListKeepsItsRoomWhileTheBoxGrowsAndSomeoneReads() {
        func bar(_ height: CGFloat, holds: Bool) -> HeldBar.TestBar { HeldBar.TestBar(height: height, holds: holds) }
        let host = UIHostingController(rootView: bar(50, holds: false))
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 360, height: 700))
        window.rootViewController = host
        host.safeAreaRegions = []
        window.isHidden = false
        func height(after next: HeldBar.TestBar) -> CGFloat {
            host.rootView = next
            host.view.setNeedsLayout()
            host.view.layoutIfNeeded()
            return host.sizeThatFits(in: CGSize(width: 360, height: 700)).height
        }

        XCTAssertEqual(height(after: bar(50, holds: false)), 50)
        XCTAssertEqual(height(after: bar(120, holds: true)), 50)
        XCTAssertEqual(height(after: bar(120, holds: false)), 120)
        XCTAssertEqual(height(after: bar(60, holds: true)), 120)
    }

    @MainActor
    func testTheEndIsAtItsPlaceOnlyRightAboveTheBox() {
        let tail = ChatTail()
        XCTAssertFalse(tail.isAtItsPlace, "Nothing is drawn")
        for (height, bottom, isRight) in [(900.0, 937.0, true), (900, 500, false), (900, 1_370, false), (200, 400, true)] {
            tail.sight = ChatTail.Sight(of: height, in: CGRect(x: 0, y: bottom - 600, width: 390, height: 600))
            XCTAssertEqual(tail.isAtItsPlace, isRight, "\(height) ending at \(bottom)")
        }
        XCTAssertNil(ChatTail.Sight(of: 900, in: CGRect(x: 0, y: 1_000, width: 390, height: 600)))
        XCTAssertEqual(ChatTail.Sight(of: 900, in: CGRect(x: 0, y: 337, width: 390, height: 600))?.anchor(forTop: 150).y, 0.5)
    }

    @MainActor
    func testTheListBeginsNearTheFoundMessageAndStaysThere() {
        let tail = ChatTail()
        XCTAssertEqual(tail.beginning(of: 0) { nil }, .bottom, "Nothing is loaded yet")
        XCTAssertEqual(tail.beginning(of: 101) { 25 }.y, 0.25)
        XCTAssertEqual(tail.beginning(of: 103) { nil }.y, 0.25, "It does not move once the list is there")
        XCTAssertEqual(ChatTail().beginning(of: 101) { nil }, .bottom)
    }
}

private extension HeldBar {
    struct TestBar: View {
        let height: CGFloat
        let holds: Bool

        var body: some View {
            HeldBar(holds: holds) { Color.clear.frame(height: height) }
        }
    }
}
