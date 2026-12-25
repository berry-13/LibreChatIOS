import LibreChatDomain
import LibreChatProtocol
import XCTest
@testable import LibreChat

extension ArchitectureTests {
    func testPhoneConversationNavigationPushesRowsAndPreservesNewChatRouteAcrossIdentityHandoff() {
        let existingID = ConversationID(rawValue: "existing")
        let localID = ConversationID(
            localDraftID: UUID(uuidString: "00000000-0000-0000-0000-000000000010")!
        )
        let canonicalID = ConversationID(rawValue: "canonical")
        var navigation = ConversationNavigationState()

        navigation.select(existingID, isPhone: true)
        navigation.select(existingID, isPhone: true)
        XCTAssertEqual(navigation.phonePath, [existingID], "Selecting one row twice must not stack duplicate chats")

        navigation.select(localID, isPhone: true)
        let presentationGeneration = navigation.detailPresentationGeneration
        XCTAssertEqual(navigation.phonePath, [existingID, localID])

        navigation.replaceIdentity(from: localID, with: canonicalID)

        XCTAssertEqual(navigation.selectedConversationID, canonicalID)
        XCTAssertEqual(navigation.resolvedConversationID(for: localID), canonicalID)
        XCTAssertEqual(
            navigation.detailPresentationGeneration,
            presentationGeneration,
            "Promoting a local draft must not replace its live ChatModel"
        )

        navigation.select(canonicalID, isPhone: true)
        XCTAssertEqual(
            navigation.phonePath,
            [existingID, localID],
            "The canonical ID must resolve to the existing local-draft route"
        )
    }

    func testTabletConversationNavigationReusesChatPresentationOnlyForIdentityHandoff() {
        let localID = ConversationID(
            localDraftID: UUID(uuidString: "00000000-0000-0000-0000-000000000011")!
        )
        let canonicalID = ConversationID(rawValue: "canonical")
        let otherID = ConversationID(rawValue: "other")
        var navigation = ConversationNavigationState()

        navigation.select(localID, isPhone: false)
        let localPresentationGeneration = navigation.detailPresentationGeneration
        navigation.replaceIdentity(from: localID, with: canonicalID)

        XCTAssertEqual(navigation.selectedConversationID, canonicalID)
        XCTAssertEqual(navigation.detailPresentationGeneration, localPresentationGeneration)

        navigation.select(otherID, isPhone: false)

        XCTAssertEqual(navigation.selectedConversationID, otherID)
        XCTAssertNotEqual(navigation.detailPresentationGeneration, localPresentationGeneration)
    }

    func testConversationNavigationReconcilesTabletAndPhoneSelectionsIndependently() {
        let firstID = ConversationID(rawValue: "first")
        var tabletNavigation = ConversationNavigationState()
        var phoneNavigation = ConversationNavigationState()

        tabletNavigation.reconcile(availableConversationIDs: [firstID], isPhone: false)
        phoneNavigation.reconcile(availableConversationIDs: [firstID], isPhone: true)

        XCTAssertEqual(tabletNavigation.selectedConversationID, firstID)
        XCTAssertNil(phoneNavigation.selectedConversationID)
        XCTAssertTrue(phoneNavigation.phonePath.isEmpty)
    }

    func testARefreshedListKeepsANewChatOpenUntilItIsDiscarded() {
        let savedID = ConversationID(rawValue: "saved")
        let newID = ConversationID(localDraftID: UUID())
        for isPhone in [true, false] {
            var navigation = ConversationNavigationState()
            navigation.select(newID, isPhone: isPhone)
            let presentation = navigation.detailPresentationGeneration

            navigation.reconcile(
                availableConversationIDs: [savedID], unsentConversationIDs: [newID], isPhone: isPhone
            )
            XCTAssertEqual(navigation.selectedConversationID, newID)
            XCTAssertEqual(navigation.detailPresentationGeneration, presentation)

            navigation.reconcile(availableConversationIDs: [savedID], isPhone: isPhone)
            XCTAssertEqual(navigation.selectedConversationID, isPhone ? nil : savedID)
        }
    }

    func testMessageSearchNavigationCarriesExactOneShotFocusAndNormalSelectionClearsIt() throws {
        let conversationID = ConversationID(rawValue: "conversation")
        let messageID = MessageID(rawValue: "matched-message")
        var navigation = ConversationNavigationState()

        navigation.selectMessage(messageID, in: conversationID, isPhone: true)

        XCTAssertEqual(navigation.phonePath, [conversationID])
        XCTAssertEqual(navigation.selectedConversationID, conversationID)
        let first = try XCTUnwrap(navigation.messageFocusRequest(for: conversationID))
        XCTAssertEqual(first.conversationID, conversationID)
        XCTAssertEqual(first.messageID, messageID)

        navigation.selectMessage(messageID, in: conversationID, isPhone: true)
        let second = try XCTUnwrap(navigation.messageFocusRequest(for: conversationID))
        XCTAssertNotEqual(second.sequence, first.sequence)
        XCTAssertEqual(
            navigation.phonePath,
            [conversationID],
            "Repeating a search focus must restart the task without stacking the same chat"
        )

        navigation.select(conversationID, isPhone: true)
        XCTAssertNil(navigation.messageFocusRequest(for: conversationID))
    }

    func testMessageSearchFocusIsScopedToSelectedConversationOnTablet() {
        let firstConversationID = ConversationID(rawValue: "first")
        let secondConversationID = ConversationID(rawValue: "second")
        let messageID = MessageID(rawValue: "matched-message")
        var navigation = ConversationNavigationState()

        navigation.select(firstConversationID, isPhone: false)
        let initialPresentation = navigation.detailPresentationGeneration
        navigation.selectMessage(messageID, in: firstConversationID, isPhone: false)

        XCTAssertEqual(navigation.detailPresentationGeneration, initialPresentation)
        XCTAssertNotNil(navigation.messageFocusRequest(for: firstConversationID))
        XCTAssertNil(navigation.messageFocusRequest(for: secondConversationID))

        navigation.select(secondConversationID, isPhone: false)
        XCTAssertNil(navigation.messageFocusRequest)
        XCTAssertNotEqual(navigation.detailPresentationGeneration, initialPresentation)
    }
}
