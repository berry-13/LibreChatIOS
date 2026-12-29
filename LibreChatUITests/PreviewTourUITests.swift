import XCTest

/// The owner preview: the same steps on every build, so two builds can be
/// compared side by side. Runs against the in-app preview server
/// (`-ui-preview`), without a network or an account.
@MainActor
final class PreviewTourUITests: XCTestCase {
    private let app = XCUIApplication()
    private let question = "Plan a relaxed weekend in Lisbon"

    override func setUp() async throws {
        continueAfterFailure = true
    }

    private func launch(
        _ state: String = "ready", arguments: [String] = [], keepsStore: Bool = false, environment: [String: String] = [:]
    ) {
        app.launchArguments = ["-ui-test-fixtures", "-ui-preview"] + arguments
        app.launchEnvironment = ["PREVIEW_STATE": state, "PREVIEW_STORE": keepsStore ? "1" : "0"]
            .merging(environment) { $1 }
        app.launch()
        XCTAssertTrue(app.descendants(matching: .any)["signed-in-root"].waitForExistence(timeout: 60))
    }

    // MARK: - The recorded story

    func test01FirstMessageToFinishedReply() {
        launch()
        // iPad opens the last chat, so the story starts with a new one there.
        if UIDevice.current.userInterfaceIdiom == .pad { element("new-chat-button").tap() }
        XCTAssertTrue(draft.waitForExistence(timeout: 10))
        pause(1.5)
        shot("01-first-screen")

        openBox()
        pause(1)
        shot("02-box-open")
        app.typeText(question)
        pause(0.6)
        shot("03-typed")

        element("composer-send").tap()
        pause(0.9)
        shot("04-just-sent")
        pause(1.6)
        shot("05-thinking")
        let sent = app.staticTexts[question].firstMatch
        XCTAssertTrue(sent.waitForExistence(timeout: 20))
        XCTAssertLessThan(sent.frame.minY, app.frame.height * 0.35, "The sent message moves to the top")
        pause(2.2)
        shot("06-tool-running")
        pause(3)
        shot("07-reply-arriving")

        openBox()
        app.typeText("What should I pack?")
        pause(0.5)
        shot("08-typed-while-replying")
        queueDraft()
        pause(0.8)
        shot("09-queued")
        // Only a closed keyboard leaves room for this whole reply and its question.
        app.scrollViews.matching(NSPredicate(format: "identifier BEGINSWITH 'chat-view-'")).firstMatch
            .coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.4)).tap()
        waitForReply(containing: "small backpack")
        pause(4)
        let next = app.staticTexts["What should I pack?"].firstMatch
        // Large letters make this reply taller than the screen, and then its
        // end is followed instead.
        let isLargeText = UIApplication.shared.preferredContentSizeCategory > .extraLarge
        XCTAssertTrue(isLargeText || (next.isHittable && next.frame.minY < app.frame.height * 0.35), "A queued message moves to the top too")
        shot("10-finished")

        app.scrollViews.firstMatch.swipeDown(velocity: .slow)
        app.scrollViews.firstMatch.swipeDown(velocity: .slow)
        pause(0.8)
        shot("11-reading")
        let latest = element("jump-to-latest")
        if latest.waitForExistence(timeout: 3) {
            latest.tap()
            pause(1)
        }
    }

    // MARK: - Opening the app

    func test00Opening() {
        launch(environment: ["PREVIEW_DELAY": "0.4"])
        let opener = element("open-sidebar-button")
        if UIDevice.current.userInterfaceIdiom == .phone {
            XCTAssertTrue(opener.waitForExistence(timeout: 10))
            XCTAssertFalse(app.buttons["placeholder-open-sidebar"].exists, "No screen in between")
            opener.tap()
            XCTAssertTrue(app.buttons["close-chats"].waitForExistence(timeout: 3), "The first tap counts")
            pause(1)
        }
        shot("00-first-tap")
    }

    func test00OpeningOnASlowNetwork() {
        guard UIDevice.current.userInterfaceIdiom == .phone else { return }
        launch("slow-start")
        let chats = app.buttons["placeholder-open-sidebar"]
        XCTAssertTrue(chats.waitForExistence(timeout: 10), "Saved chats can be reached while the models load")
        pause(0.5)
        shot("00-slow-network")
        chats.tap()
        XCTAssertTrue(app.buttons["close-chats"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.buttons["conversation-preview-0"].waitForExistence(timeout: 5))
        pause(12)
        XCTAssertTrue(app.buttons["close-chats"].isHittable, "The new chat arriving does not close the list")
        app.buttons["close-chats"].tap()
        XCTAssertTrue(draft.waitForExistence(timeout: 5))
        shot("00-slow-network-ready")
    }

    // MARK: - Other states

    func test02Stopped() {
        launch()
        send(question)
        pause(7)
        element("composer-send").tap()
        pause(2)
        shot("12-stopped")
    }

    func test03ReplyFails() {
        launch("fails")
        send(question)
        let reason = app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "did not answer in time"))
        XCTAssertTrue(reason.firstMatch.waitForExistence(timeout: 45), "A failed reply must say why")
        XCTAssertTrue(app.buttons["Stop response"].waitForNonExistence(timeout: 2), "Nothing is left to stop")
        shot("13-reply-failed")
    }

    func test04SendRefused() {
        launch("refused")
        send(question)
        pause(3)
        shot("14-send-refused")
        XCTAssertEqual(draft.value as? String, question, "A refused message must return to the box")
    }

    func test05Offline() {
        launch(arguments: ["-offline-fixture"])
        pause(2)
        shot("15-offline")
    }

    func test06NoModels() {
        launch("no-models")
        // iPad opens the last chat, which stays readable without a model.
        if UIDevice.current.userInterfaceIdiom == .pad { return shot("16-no-models") }
        let reason = app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "No models are available"))
        XCTAssertTrue(reason.firstMatch.waitForExistence(timeout: 8), "Having no models must be explained")
        shot("16-no-models")
    }

    func test07LoadingAndSavedChat() {
        launch("loading")
        openSavedChat()
        pause(1)
        shot("17-loading-chat")
        launch()
        openSavedChat()
        _ = app.buttons["chat-new-chat-button"].waitForExistence(timeout: 15)
        pause(1)
        shot("18-saved-chat")
    }

    func test08LongTextAndMenus() {
        launch()
        XCTAssertTrue(draft.waitForExistence(timeout: 10))
        openBox()
        app.typeText((1...12).map { "Line \($0) of a longer message" }.joined(separator: "\n"))
        pause(0.8)
        shot("19-long-text")
        element("attachment-menu").tap()
        pause(1)
        shot("20-plus-menu")
    }

    func test09ModelPicker() {
        launch()
        XCTAssertTrue(draft.waitForExistence(timeout: 10))
        let model = element("execution-envelope")
        if !model.waitForExistence(timeout: 2) { draft.tap() }
        guard model.waitForExistence(timeout: 5) else { return XCTFail("No way to change the model") }
        model.tap()
        pause(1.5)
        shot("21-model-picker")
    }

    func test10Attachment() {
        launch()
        XCTAssertTrue(draft.waitForExistence(timeout: 10))
        element("attachment-menu").tap()
        element("attach-existing-file").tap()
        let file = app.staticTexts["Budget.pdf"].firstMatch
        guard file.waitForExistence(timeout: 8) else { return shot("22-attachment-missing") }
        file.tap()
        pause(1)
        let confirm = app.buttons["Attach"].firstMatch
        if confirm.exists { confirm.tap() }
        pause(1.5)
        shot("22-attachment")
    }

    // MARK: - A reply with everything in it

    func test11RichReply() {
        launch()
        if UIDevice.current.userInterfaceIdiom == .pad { element("new-chat-button").tap() }
        send("Make me a trip budget.\nWe are two people.")
        waitForReply(containing: "Sleeping")
        shot("40-rich-list-arriving")
        waitForReply(containing: "Breakfast")
        shot("41-rich-table-arriving")
        let latest = element("jump-to-latest")
        if latest.exists { latest.tap() }
        waitForReply(containing: "def left")
        shot("42-rich-code-arriving")
        waitForReply(containing: "lists current prices")
        let chat = app.scrollViews.matching(NSPredicate(format: "identifier BEGINSWITH 'chat-view-'")).firstMatch
        // The same pictures in every version: the whole screen for the reply.
        if app.keyboards.firstMatch.exists {
            chat.coordinate(withNormalizedOffset: CGVector(dx: 0.98, dy: 0.3)).tap()
            XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 5), "A tap in the chat closes the keyboard")
        }
        pause(2)
        if latest.exists { latest.tap() }
        pause(1)
        shot("43-rich-end")
        let copy = element("copy-code")
        if copy.exists, copy.isHittable {
            copy.tap()
            pause(0.4)
            shot("44-rich-copied")
        }
        chat.swipeDown(velocity: .slow)
        pause(1)
        shot("45-rich-middle")
        let cell = app.staticTexts.containing(NSPredicate(format: "label ENDSWITH %@", "Trams and trains")).firstMatch
        if cell.exists, cell.isHittable {
            cell.swipeLeft()
            pause(1)
            shot("46-rich-table-sideways")
        }
        chat.swipeDown(velocity: .slow)
        chat.swipeDown(velocity: .slow)
        pause(1)
        shot("47-rich-top")
    }

    func test12SelectText() {
        launch()
        openSavedChat("conversation-preview-1")
        guard let actions = lastButton("reply-actions") else { return XCTFail("No reply actions") }
        actions.tap()
        let select = app.buttons["Select text"]
        guard select.waitForExistence(timeout: 3) else { return }
        select.tap()
        XCTAssertTrue(app.textViews.firstMatch.waitForExistence(timeout: 5))
        pause(1)
        shot("48-select-text")
        app.textViews.firstMatch.swipeUp(velocity: .slow)
        pause(1)
        shot("48-select-text-end")
    }

    // MARK: - Actions, models, swipes and the chat list

    func test13ReplyActions() {
        launch()
        openSavedChat()
        guard let copy = lastButton("copy-answer") else { return XCTFail("No copy under the reply") }
        shot("50-reply-actions")
        copy.tap()
        pause(0.5)
        shot("51-answer-copied")
        app.buttons.matching(identifier: "reply-actions").allElementsBoundByIndex.last?.tap()
        pause(1)
        shot("52-more-actions")
    }

    func test14RecentModels() {
        launch()
        XCTAssertTrue(draft.waitForExistence(timeout: 10))
        for (provider, model) in [("openAI", "gpt-5.2"), ("anthropic", "claude-sonnet-4-5")] {
            openModels()
            let row = app.buttons["target-provider-endpoint:\(provider)"]
            guard row.waitForExistence(timeout: 5) else { return XCTFail("No providers") }
            row.tap()
            app.buttons["target-option-endpoint:\(provider):\(model)"].tap()
            pause(1)
        }
        openModels()
        let recent = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'recent-option-'"))
        XCTAssertTrue(recent.firstMatch.waitForExistence(timeout: 5))
        pause(1)
        shot("53-recent-models")
        XCTAssertEqual(recent.count, 2, "The two picked models")
        recent.element(boundBy: 1).tap()
        XCTAssertTrue(recent.firstMatch.waitForNonExistence(timeout: 5), "One tap picks a recent model")
        pause(1)
        shot("54-recent-picked")
    }

    func test15SwipeChats() {
        launch()
        openList()
        let row = app.buttons["conversation-preview-2"]
        XCTAssertTrue(row.waitForExistence(timeout: 8))
        row.swipeRight(velocity: .slow)
        pause(0.8)
        shot("55-swipe-pin")
        if app.buttons["Pin"].exists { app.buttons["Pin"].tap() }
        XCTAssertTrue(app.staticTexts["Pinned"].waitForExistence(timeout: 5))
        pause(1)
        shot("56-pinned")
        let other = app.buttons["conversation-preview-4"]
        other.swipeLeft(velocity: .slow)
        pause(0.8)
        shot("57-swipe-archive-delete")
        app.buttons["Delete"].firstMatch.tap()
        pause(1)
        shot("58-delete-question")
        XCTAssertTrue(other.exists, "Nothing is deleted before the answer")
    }

    func test16SwipeOpensChats() {
        guard UIDevice.current.userInterfaceIdiom == .phone else { return }
        launch()
        openSavedChat()
        pause(1)
        let edge = app.coordinate(withNormalizedOffset: CGVector(dx: 0.003, dy: 0.5))
        let middle = app.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.5))
        edge.press(forDuration: 0.05, thenDragTo: middle, withVelocity: .slow, thenHoldForDuration: 0.1)
        XCTAssertTrue(app.buttons["close-chats"].waitForExistence(timeout: 3), "The swipe opens the list")
        pause(1)
        shot("59-list-from-edge")
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.97, dy: 0.5)).tap()
        XCTAssertTrue(app.buttons["close-chats"].waitForNonExistence(timeout: 3), "A tap beside the list closes it")
    }

    func test17HapticsSwitch() {
        launch()
        openList()
        app.buttons["account-menu-button"].firstMatch.tap()
        let toggle = app.switches["settings-haptics"]
        for _ in 0..<5 where !(toggle.exists && toggle.isHittable) { app.swipeUp(velocity: .slow) }
        XCTAssertTrue(toggle.isHittable)
        pause(1)
        shot("60-haptics-switch")
    }

    func test18Controls() {
        launch("controls")
        pause(1)
        shot("61-controls")
        for (index, name) in ["copy-code", "copy-answer", "Copy key", "Copy agent ID", "Copy setup key"].enumerated() {
            // A row with a title reads both together.
            let button = name == "Copy agent ID"
                ? app.buttons.matching(NSPredicate(format: "label CONTAINS[c] 'agent ID'")).firstMatch
                : app.buttons[name].firstMatch
            for _ in 0..<5 where !(button.exists && button.isHittable) { app.swipeUp(velocity: .slow) }
            button.tap()
            pause(0.4)
            shot("62-copied-\(index + 1)")
        }
        pause(2.5)
        shot("63-controls-again")
    }

    func test19TryAgainAfterThinking() {
        launch()
        if UIDevice.current.userInterfaceIdiom == .pad { element("new-chat-button").tap() }
        send(question)
        let again = app.buttons["regenerate-answer"]
        XCTAssertTrue(again.waitForExistence(timeout: 60), "A reply with thinking and a tool can be tried again")
        pause(1)
        shot("64-try-again")
        again.tap()
        let confirm = app.buttons["response-regeneration-submit"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 5))
        confirm.tap()
        XCTAssertTrue(app.buttons["Previous branch"].waitForExistence(timeout: 60), "Both replies are kept")
        XCTAssertTrue(again.waitForExistence(timeout: 60))
        pause(1)
        shot("65-second-reply")
    }

    // MARK: - Main buttons

    /// Every place with a filled button; the recording shows each one pressed.
    func test20MainButtons() {
        for page in 0..<4 {
            launch("buttons", environment: ["PREVIEW_PAGE": "\(page)"])
            pause(1)
            shot("70-buttons-\(page + 1)")
            for index in page * 6..<page * 6 + 6 {
                let button = app.buttons["main-\(index)"]
                XCTAssertTrue(button.waitForExistence(timeout: 5))
                if !button.isHittable { app.swipeUp(velocity: .slow) }
                // Leaving the button before lifting the finger keeps it from acting.
                let start = button.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
                start.press(forDuration: 0.8, thenDragTo: start.withOffset(CGVector(dx: 0, dy: 160)))
                pause(0.3)
            }
            app.swipeUp()
            pause(0.6)
            shot("70-buttons-\(page + 1)-end")
        }
    }

    func test21MainButtonsBefore() {
        for page in 0..<4 {
            launch("buttons-old", environment: ["PREVIEW_PAGE": "\(page)"])
            pause(1)
            shot("71-before-\(page + 1)")
        }
    }

    func test22Approval() {
        launch("approval")
        pause(1)
        shot("72-approval")
        app.buttons["Approve"].tap()
        app.buttons["Saturday"].tap()
        pause(0.6)
        shot("72-approval-chosen")
        XCTAssertTrue(app.buttons["Submit decision"].isEnabled)
        let answer = app.textFields.matching(NSPredicate(format: "placeholderValue == 'Or type an answer'")).firstMatch
        let field = answer.exists ? answer : app.textViews.firstMatch
        guard field.waitForExistence(timeout: 3) else { return note("answer", app.debugDescription) }
        field.tap()
        app.typeText("Sunday afternoon, if the weather is good, otherwise one of the evenings next week")
        pause(0.6)
        shot("72-answer-typed")
    }

    // MARK: - Finding an old chat

    private func search(_ words: String) {
        openList()
        let field = app.searchFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 8))
        for _ in 0..<4 where field.value(forKey: "hasKeyboardFocus") as? Bool != true {
            field.tap()
            pause(0.8)
        }
        let clear = field.buttons["Clear text"]
        if clear.exists { clear.tap() }
        app.typeText(words)
    }

    /// In the chat, not in the list that stands beside it on a tablet.
    private func isShown(_ words: String) -> Bool {
        let texts = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", words))
        guard texts.firstMatch.waitForExistence(timeout: 10) else { return false }
        let edge = UIDevice.current.userInterfaceIdiom == .pad ? app.searchFields.firstMatch.frame.maxX : 0
        // The list that slides away shows the same words.
        for _ in 0..<8 {
            pause(1.2)
            if app.searchFields.firstMatch.exists, edge == 0 { continue }
            if texts.allElementsBoundByIndex.contains(where: { $0.frame.minX > edge && $0.isHittable }) { return true }
        }
        return false
    }

    func test31FindByText() {
        launch("find")
        search("vien")
        pause(1.5)
        shot("90-found")
        app.typeText("na")
        pause(1.5)
        shot("90-found-word")
        app.segmentedControls.firstMatch.buttons["Messages"].tap()
        pause(1.5)
        shot("91-messages")
        app.segmentedControls.firstMatch.buttons["Chats"].tap()
        pause(1.5)
        app.buttons["search-conversation-preview-old-1"].tap()
        let isAtTheWords = isShown("night train to Vienna")
        shot("92-opened")
        XCTAssertTrue(isAtTheWords, "The chat opens at the words")
        openList()
        pause(1)
        shot("92-back-in-the-list")
    }

    func test32SearchStates() {
        launch("find", environment: ["PREVIEW_SEARCH_DELAY": "5"])
        search("li")
        pause(1.5)
        shot("93-first-letters")
        app.typeText("ttle zeppelin")
        pause(1)
        shot("93-searching")
        pause(6)
        shot("93-nothing")
    }

    func test33SearchWithoutNetwork() {
        launch("lost")
        openSavedChat("conversation-preview-1")
        pause(2)
        search("week 41 in short")
        pause(2.5)
        shot("94-no-network")
        let hit = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'search-conversation-'")).firstMatch
        guard hit.waitForExistence(timeout: 3) else { return XCTFail("Saved chats are found without a network") }
        hit.tap()
        let isAtTheWords = isShown("Week 41 in short")
        shot("94-opened-without-network")
        XCTAssertTrue(isAtTheWords, "The saved chat opens at the words")
    }

    func test34NothingWithoutNetwork() {
        launch("lost")
        search("zeppelin")
        pause(2.5)
        shot("95-nothing-without-network")
    }

    func test36FindInAVeryLongChat() {
        launch("find", environment: ["PREVIEW_WAY": "0"])
        search("week 41 in short")
        pause(2)
        app.buttons["search-conversation-preview-1"].firstMatch.tap()
        let isAtTheWords = isShown("Week 41 in short")
        shot("97-very-long-chat")
        XCTAssertTrue(isAtTheWords, "The long chat opens at the words")
        XCTAssertTrue(app.buttons["jump-to-latest"].exists, "There is a way to the newest message")
    }

    /// Saved chat, and the server answers a second later: it must not move.
    func test37SavedChatAndASlowServer() {
        launch("find", environment: ["PREVIEW_DELAY": "1"])
        openSavedChat("conversation-preview-1")
        pause(4)
        openSavedChat()
        pause(3)
        search("week 41 in short")
        pause(3)
        app.buttons["search-conversation-preview-1"].firstMatch.tap()
        let isAtTheWords = isShown("Week 41 in short")
        pause(2)
        shot("98-saved-and-slow")
        XCTAssertTrue(isAtTheWords)
    }

    func test38FoundMessageIsGone() {
        launch("gone")
        search("vienna")
        pause(1.5)
        app.buttons["search-conversation-preview-old-1"].tap()
        let notice = app.staticTexts["The message you looked for is no longer in this chat."]
        XCTAssertTrue(notice.waitForExistence(timeout: 10))
        pause(0.6)
        shot("98-gone")
        XCTAssertFalse(app.staticTexts["Loading messages…"].exists)
    }

    func test39TryAgainGoesToTheWords() {
        launch("first-fails")
        search("vienna")
        pause(1.5)
        app.buttons["search-conversation-preview-old-1"].tap()
        let again = app.buttons["Try again"].firstMatch
        XCTAssertTrue(again.waitForExistence(timeout: 10))
        pause(0.6)
        shot("99-not-loaded")
        again.tap()
        XCTAssertTrue(isShown("night train to Vienna"), "Trying again goes to the words")
        shot("99-tried-again")
    }

    func test40FoundWithoutTheWords() {
        launch("find")
        search("sleeper")
        pause(1.5)
        app.buttons["search-conversation-preview-old-1"].tap()
        XCTAssertTrue(app.buttons["jump-to-latest"].waitForExistence(timeout: 10))
        pause(1)
        shot("99-without-the-words")
        XCTAssertTrue(element("chat-transient-toast").label.contains("similar word"))
    }

    /// The words are near the top of one paragraph of several screens.
    func test43WordsInALongParagraph() {
        launch("find")
        search("periwinkle")
        pause(1.5)
        app.buttons["search-conversation-preview-old-2"].tap()
        XCTAssertTrue(app.buttons["jump-to-latest"].waitForExistence(timeout: 10))
        pause(1)
        shot("99-long-paragraph")
    }

    func test44SendAfterFindingAChat() {
        launch("find")
        search("week 41 in short")
        pause(2)
        app.buttons["search-conversation-preview-1"].firstMatch.tap()
        XCTAssertTrue(isShown("Week 41 in short"))
        openBox()
        app.typeText(question)
        element("composer-send").tap()
        pause(2.5)
        shot("99-sent-after-finding")
        let sent = app.staticTexts[question].firstMatch
        XCTAssertTrue(sent.exists && sent.isHittable, "What was sent is in sight at once, not only with the reply")
        waitForReply(containing: "Lisbon")
        pause(3)
        // Large letters make the reply taller than the screen: its end is followed.
        let isLargeText = UIApplication.shared.preferredContentSizeCategory > .extraLarge
        XCTAssertTrue(isLargeText || sent.isHittable, "It stays there while the reply arrives")
    }

    /// From the middle of the long chat to its end.
    func test47ArrowAfterFindingAChat() {
        launch("find")
        search("week 41 in short")
        pause(2)
        app.buttons["search-conversation-preview-1"].firstMatch.tap()
        XCTAssertTrue(isShown("Week 41 in short"))
        element("jump-to-latest").tap()
        pause(2)
        shot("99-arrow-to-the-end")
        XCTAssertTrue(app.staticTexts.allElementsBoundByIndex.contains { $0.isHittable && $0.frame.minY > 150 }, "The chat is not empty")
        XCTAssertFalse(element("jump-to-latest").exists, "It is at the end")
    }

    /// The same again and again, sooner and later after the chat has opened.
    func test48ArrowAgainAndAgain() {
        for round in 1...5 {
            try? FileManager.default.removeItem(atPath: "/tmp/preview-way.txt")
            launch("find")
            search("week 41 in short")
            pause(1)
            app.buttons["search-conversation-preview-1"].firstMatch.tap()
            let arrow = element("jump-to-latest")
            XCTAssertTrue(arrow.waitForExistence(timeout: 30))
            pause(Double(round - 1) * 0.4)
            arrow.tap()
            pause(3)
            shot("99-again-\(round)")
            let isFilled = app.staticTexts.allElementsBoundByIndex.contains { $0.isHittable && $0.frame.minY > 150 }
            XCTAssertTrue(isFilled, "The chat is not empty, round \(round)")
            XCTAssertFalse(arrow.exists, "It is at the end, round \(round)")
            note("way-\(round)", "\(isFilled)\n" + ((try? String(contentsOfFile: "/tmp/preview-way.txt", encoding: .utf8)) ?? ""))
            app.terminate()
        }
    }

    /// A long chat opens at its end, never in the empty space below it.
    func test49OpenedAgainAndAgain() {
        for round in 1...5 {
            try? FileManager.default.removeItem(atPath: "/tmp/preview-way.txt")
            launch("find")
            openSavedChat("conversation-preview-1")
            pause(2.5)
            shot("99-opened-\(round)")
            let isFilled = app.staticTexts.allElementsBoundByIndex.contains { $0.isHittable && $0.frame.minY > 150 }
            XCTAssertTrue(isFilled, "The chat is not empty, round \(round)")
            XCTAssertFalse(element("jump-to-latest").exists, "It is at the end, round \(round)")
            note("opened-\(round)", "\(isFilled)\n" + ((try? String(contentsOfFile: "/tmp/preview-way.txt", encoding: .utf8)) ?? ""))
            app.terminate()
        }
    }

    /// Someone scrolls right after opening. The older messages come six seconds
    /// later here, in the middle of it: the page stays under the finger.
    func testEarlySwipe() {
        // Every week has the same text: only its question tells them apart.
        func question(_ week: Int) -> XCUIElement {
            app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH %@", "Question \(week): what changed")).firstMatch
        }
        func height() -> Int { question(80).exists ? Int(question(80).frame.minY) : -9_999 }
        func drag(_ distance: CGFloat, hold: TimeInterval) {
            let from = app.coordinate(withNormalizedOffset: CGVector(dx: 0.7, dy: 0.4))
            from.press(
                forDuration: 0.05, thenDragTo: from.withOffset(CGVector(dx: 0, dy: distance)),
                withVelocity: .slow, thenHoldForDuration: hold
            )
        }
        for round in 1...5 {
            for way in ["rest", "hold", "tap", "fling"] {
                try? FileManager.default.removeItem(atPath: "/tmp/preview-way.txt")
                launch("find", environment: ["PREVIEW_OLDER": way == "hold" ? "7000" : "12000"])
                openSavedChat("conversation-preview-1")
                let start = height()
                switch way {
                case "tap": app.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.5)).tap()
                case "fling": app.swipeDown(velocity: .fast)
                default: drag(140, hold: way == "hold" ? 8 : 0.1)
                }
                // Pulled too far, the page springs back first.
                pause(1)
                let before = height()
                if round <= 2 { shot("99-\(way)-\(round)-1") }
                pause(way == "hold" ? 2 : 13)
                let after = height()
                if round <= 2 { shot("99-\(way)-\(round)-2") }
                app.swipeDown()
                pause(1.5)
                let older = question(79).exists || question(78).exists || question(77).exists
                if round <= 2 { shot("99-\(way)-\(round)-3") }
                print("WAY \(way) \(round) \(abs(before - after) <= 12 ? "same" : "moved") start \(start) before \(before) after \(after) older \(older)")
                note("\(way)-\(round)", (try? String(contentsOfFile: "/tmp/preview-way.txt", encoding: .utf8)) ?? "")
                app.terminate()
            }
        }
    }
    /// Does a tap on "Try again" under a chat that was just opened ever get lost?
    func testTapAgain() {
        let isPad = UIDevice.current.userInterfaceIdiom == .pad
        let confirm = app.buttons["response-regeneration-submit"]
        for start in 1...4 {
            try? FileManager.default.removeItem(atPath: "/tmp/preview-way.txt")
            launch("file-gone", arguments: isPad ? [] : ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityL"])
            for round in 1...12 {
                openSavedChat(round.isMultiple(of: 2) ? "conversation-preview-0" : "conversation-preview-2")
                if round.isMultiple(of: 3) { pause(1) }
                guard let again = lastButton("regenerate-answer") else { print("TAP \(start) \(round) no button"); continue }
                let place = again.frame
                print("AT \(ProcessInfo.processInfo.systemUptime)")
                again.tap()
                if confirm.waitForExistence(timeout: 5) {
                    print("TAP \(start) \(round) fine")
                } else {
                    shot("tap-\(start)-\(round)")
                    let second = lastButton("regenerate-answer")
                    let now = second?.frame ?? .zero
                    second?.tap()
                    let helps = confirm.waitForExistence(timeout: 5)
                    print("TAP \(start) \(round) lost, before \(place) now \(now), second tap \(helps ? "works" : "lost too")")
                }
                if confirm.exists { app.buttons["Cancel"].firstMatch.tap(); _ = confirm.waitForNonExistence(timeout: 5) }
            }
            note("tap-\(start)", (try? String(contentsOfFile: "/tmp/preview-way.txt", encoding: .utf8)) ?? "")
            app.terminate()
        }
    }
    /// Does the chat ever stay on its loading sign when it opens at found words?
    /// Words near the start, in the middle and at the end, in small and large text.
    func testFindAgain() { findAgain(["L", "L", "AccessibilityL", "AccessibilityXXXL"]) }
    func testFindAgainLarge() { findAgain(Array(repeating: "AccessibilityXXXL", count: 4)) }

    private func findAgain(_ sizes: [String]) {
        for round in 1...24 {
            let week = [1, 22, 41, 60, 79, 80][(round - 1) % 6]
            let size = sizes[(round - 1) / 6]
            try? FileManager.default.removeItem(atPath: "/tmp/preview-way.txt")
            launch("find", arguments: ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategory\(size)"])
            search("week \(week) in short")
            pause(2)
            let start = Date()
            app.buttons["search-conversation-preview-1"].firstMatch.tap()
            let seconds = secondsUntilShown("Week \(week) in short", since: start)
            if seconds < 0 || seconds > 15 || round % 6 == 1 { shot("find-\(round)") }
            let arrow = element("jump-to-latest")
            var end = "no arrow"
            if arrow.exists {
                arrow.tap()
                pause(3)
                let last = app.buttons.matching(NSPredicate(format: "label == 'Copy answer'")).allElementsBoundByIndex
                    .map(\.frame.maxY).max() ?? 0
                end = "\(arrow.exists ? "elsewhere" : "end") last \(Int(last)) box \(Int(draft.frame.minY))"
                if round % 6 == 1 { shot("find-end-\(round)") }
            }
            print("TAP find \(round) week \(week) \(size) \(seconds < 0 ? "never" : String(format: "%.1f", seconds)) then \(end)")
            note("find-\(round)", (try? String(contentsOfFile: "/tmp/preview-way.txt", encoding: .utf8)) ?? "")
            app.terminate()
        }
    }

    private func secondsUntilShown(_ text: String, since start: Date) -> Double {
        let words = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", text))
        let edge = UIDevice.current.userInterfaceIdiom == .pad ? app.searchFields.firstMatch.frame.maxX : 0
        while Date().timeIntervalSince(start) < 45 {
            pause(0.5)
            if app.searchFields.firstMatch.exists, edge == 0 { continue }
            if words.allElementsBoundByIndex.contains(where: { $0.frame.minX > edge && $0.isHittable }) {
                return Date().timeIntervalSince(start)
            }
        }
        return -1
    }

    /// Filmed: a chat opens at found words, then goes from its end to others.
    func testFindTwice() {
        launch("find", environment: ["PREVIEW_WAY": "0"])
        search("week 41 in short")
        pause(2)
        app.buttons["search-conversation-preview-1"].firstMatch.tap()
        XCTAssertTrue(isShown("Week 41 in short"))
        element("jump-to-latest").tap()
        pause(2)
        search("week 13 in short")
        pause(2)
        app.buttons["search-conversation-preview-1"].firstMatch.tap()
        pause(1)
        XCTAssertTrue(isShown("Week 13 in short"))
        pause(1)
    }

    func testOpenWays() {
        for round in 1...6 {
            for way in ["L", "AccessibilityL", "AccessibilityXXXL"] {
                try? FileManager.default.removeItem(atPath: "/tmp/preview-way.txt")
                launch("find", arguments: ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategory\(way)"])
                pause(1)
                openSavedChat("conversation-preview-1")
                pause(3)
                let isFilled = app.staticTexts.allElementsBoundByIndex.contains { $0.isHittable && $0.frame.minY > 150 }
                let isAtEnd = !element("jump-to-latest").exists
                let last = app.buttons.matching(NSPredicate(format: "label == 'Copy answer'")).allElementsBoundByIndex
                    .map(\.frame.maxY).max() ?? 0
                let box = draft.frame.minY
                print("WAY \(way) \(round) \(isFilled ? "filled" : "empty") \(isAtEnd ? "end" : "elsewhere") last \(Int(last)) box \(Int(box))")
                if round <= 2 { shot("99-\(way)-\(round)") }
                note("\(way)-\(round)", (try? String(contentsOfFile: "/tmp/preview-way.txt", encoding: .utf8)) ?? "")
                app.terminate()
            }
        }
    }

    /// Opened from search, and then from the list before the server answered.
    func test45OpenedAgainWhileLoading() {
        launch("find", environment: ["PREVIEW_DELAY": "3"])
        search("week 41 in short")
        pause(3)
        app.buttons["search-conversation-preview-1"].firstMatch.tap()
        pause(0.8)
        openList()
        let clear = app.searchFields.firstMatch.buttons["Clear text"]
        if clear.waitForExistence(timeout: 3) { clear.tap() }
        let row = app.buttons["conversation-preview-1"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        row.tap()
        let chat = app.scrollViews["chat-view-preview-1"]
        XCTAssertTrue(chat.waitForExistence(timeout: 20), "It does not load for good")
        pause(2)
        shot("99-opened-again")
        XCTAssertFalse(app.staticTexts["Loading messages…"].exists)
    }

    func test46HoldingTheListIsNotHoldingPlus() {
        guard UIDevice.current.userInterfaceIdiom == .phone else { return }
        launch()
        XCTAssertTrue(draft.waitForExistence(timeout: 10))
        pause(1)
        let plus = element("attachment-menu").frame
        openList()
        pause(1)
        app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: plus.midX, dy: plus.midY)).press(forDuration: 1)
        XCTAssertFalse(app.buttons["all-photos"].waitForExistence(timeout: 2))
    }

    // MARK: - Recent photos

    func test41TapAndSlowTapOpenTheMenu() {
        launch()
        XCTAssertTrue(draft.waitForExistence(timeout: 10))
        pause(1.5)
        for seconds in [0, 0.2] {
            let plus = element("attachment-menu")
            if seconds == 0 { plus.tap() } else { plus.press(forDuration: seconds) }
            XCTAssertTrue(app.buttons["attach-photo"].waitForExistence(timeout: 3))
            pause(1)
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.2)).tap()
            pause(1)
        }
    }

    func test42RecentPhotos() {
        launch()
        XCTAssertTrue(draft.waitForExistence(timeout: 10))
        pause(1.5)
        element("attachment-menu").press(forDuration: 1)
        let all = app.buttons["all-photos"]
        guard all.waitForExistence(timeout: 5) else { shot("100-no-recent"); return XCTFail("Holding shows the recent photos") }
        let photos = app.images.matching(NSPredicate(format: "identifier == 'PXGGridLayout-Info' OR label BEGINSWITH 'Photo,'"))
        let hasPhotos = photos.firstMatch.waitForExistence(timeout: 30)
        pause(1)
        shot("100-recent-first-time")
        // The system explains itself once, over the row.
        let understood = app.buttons["OK"].firstMatch
        if understood.waitForExistence(timeout: 3) { understood.tap() }
        pause(1)
        shot("100-recent")
        if !hasPhotos { note("recent", app.debugDescription); return XCTFail("No photos in the row") }
        photos.element(boundBy: 0).coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        XCTAssertTrue(all.waitForNonExistence(timeout: 5), "One tap is enough")
        let remove = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Remove photo-'"))
        XCTAssertTrue(remove.firstMatch.waitForExistence(timeout: 30))
        pause(3)
        shot("101-picked")
        // With text and the keyboard open.
        openBox()
        app.typeText("What is on this picture?")
        element("attachment-menu").press(forDuration: 1)
        XCTAssertTrue(all.waitForExistence(timeout: 5))
        _ = photos.firstMatch.waitForExistence(timeout: 30)
        pause(1)
        shot("101-with-text")
        all.tap()
        XCTAssertTrue(app.buttons["Cancel"].firstMatch.waitForExistence(timeout: 20), "All photos opens the normal picker")
        pause(2)
        shot("102-all-photos")
    }

    /// Run by the workflow after it has emptied the library.
    func test48NoPhotosOnThePhone() {
        launch()
        XCTAssertTrue(draft.waitForExistence(timeout: 10))
        pause(1.5)
        element("attachment-menu").press(forDuration: 1)
        XCTAssertTrue(app.buttons["all-photos"].waitForExistence(timeout: 5))
        pause(6)
        shot("103-no-photos")
        let understood = app.buttons["OK"].firstMatch
        if understood.exists { understood.tap() }
        pause(2)
        shot("103-no-photos-after")
        note("empty", app.debugDescription)
    }

    // MARK: - Locked

    private var unlock: XCUIElement { app.buttons["Unlock"].firstMatch }

    /// Older builds do not lock at the start of the sample data.
    private func launchLocked() {
        app.launchArguments = ["-ui-test-fixtures", "-ui-preview", "-librechat.local-app-lock", "YES"]
        app.launchEnvironment = ["PREVIEW_STATE": "ready", "PREVIEW_STORE": "0", "PREVIEW_BANNER": "1"]
        app.launch()
        let root = element("signed-in-root")
        for _ in 0..<60 where !unlock.exists && !root.exists { pause(1) }
    }

    private func open() {
        if unlock.exists { unlock.tap() }
        XCTAssertTrue(element("signed-in-root").waitForExistence(timeout: 20))
        XCTAssertTrue(draft.waitForExistence(timeout: 20))
        pause(1)
    }

    /// Out to the app switcher and back, with what is open.
    private func leaveAndReturn(_ name: String) {
        shot("\(name)-1-open")
        let home = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        home.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.998)).press(
            forDuration: 0.05, thenDragTo: home.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)),
            withVelocity: .slow, thenHoldForDuration: 1.2
        )
        pause(1.5)
        shot("\(name)-2-switcher")
        app.activate()
        XCTAssertTrue(unlock.waitForExistence(timeout: 10), "Locked on the return")
        shot("\(name)-3-back")
        XCTAssertTrue(unlock.isHittable, "Nothing stands in front of the lock")
        let readable = app.staticTexts.allElementsBoundByIndex.map(\.label)
        note("lock", readable.joined(separator: "\n"))
        XCTAssertEqual(readable.filter { $0 != "Unlock" }, ["LibreChat is locked"], "Nothing else can be read")
        XCTAssertFalse(app.keyboards.firstMatch.exists)
        unlock.tap()
        XCTAssertTrue(element("signed-in-root").waitForExistence(timeout: 20))
        pause(1.5)
        shot("\(name)-4-unlocked")
        app.terminate()
    }

    func test50LockedAtTheStart() {
        launchLocked()
        shot("110-start")
        XCTAssertTrue(unlock.exists)
        XCTAssertFalse(element("server-banner").exists)
        pause(1.5)
        shot("110-start-later")
        open()
        XCTAssertTrue(element("server-banner").waitForExistence(timeout: 5), "The notice is back")
        shot("110-start-unlocked")
    }

    func test51LockWhileTyping() {
        launchLocked(); open()
        openBox()
        app.typeText("What did the doctor say about the results?")
        pause(0.5)
        leaveAndReturn("111-typing")
    }

    func test52LockOverSettings() {
        launchLocked(); open()
        openList()
        app.buttons["account-menu-button"].firstMatch.tap()
        pause(1.5)
        leaveAndReturn("112-settings")
    }

    func test53LockOverAQuestion() {
        launchLocked(); open()
        openList()
        let row = app.buttons["conversation-preview-4"]
        XCTAssertTrue(row.waitForExistence(timeout: 8))
        row.swipeLeft(velocity: .slow)
        pause(0.8)
        app.buttons["Delete"].firstMatch.tap()
        pause(1)
        leaveAndReturn("113-question")
    }

    func test54LockOverAPicture() {
        launchLocked(); open()
        openSavedChat("conversation-preview-4")
        let pictures = app.buttons.matching(identifier: "message-picture")
        XCTAssertTrue(pictures.firstMatch.waitForExistence(timeout: 10))
        app.scrollViews.matching(NSPredicate(format: "identifier BEGINSWITH 'chat-view-'")).firstMatch.swipeDown(velocity: .slow)
        pause(1.2)
        guard let picture = pictures.allElementsBoundByIndex.last(where: { $0.isHittable && $0.frame.midY > app.frame.height * 0.25 }) else {
            return XCTFail("No picture to tap")
        }
        picture.tap()
        XCTAssertTrue(app.buttons["Close"].firstMatch.waitForExistence(timeout: 10))
        pause(1)
        leaveAndReturn("114-picture")
    }

    func test55LockOverAMenu() {
        launchLocked(); open()
        element("attachment-menu").tap()
        pause(1)
        leaveAndReturn("115-menu")
    }

    func test56LockOverRecentPhotos() {
        launchLocked(); open()
        element("attachment-menu").press(forDuration: 1)
        XCTAssertTrue(app.buttons["all-photos"].waitForExistence(timeout: 5))
        pause(3)
        leaveAndReturn("116-recent")
    }

    func test57LockOverAllPhotos() {
        launchLocked(); open()
        element("attachment-menu").tap()
        app.buttons["attach-photo"].tap()
        XCTAssertTrue(app.buttons["Cancel"].firstMatch.waitForExistence(timeout: 20))
        // A swipe while the photos still load does not leave the app.
        pause(10)
        leaveAndReturn("117-photos")
    }

    func test58LockOverModels() {
        launchLocked(); open()
        openModels()
        pause(1.5)
        leaveAndReturn("118-models")
    }

    // MARK: - Try again with files

    private func tryAgain(_ state: String) {
        launch(state)
        openSavedChat("conversation-preview-2")
        pause(1)
        shot("120-\(state)-1-chat")
        guard let again = lastButton("regenerate-answer") else { return XCTFail("A question with a file can be asked again") }
        again.tap()
        let confirm = app.buttons["response-regeneration-submit"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 5))
        confirm.tap()
    }

    func test60TryAgainWithAFile() {
        tryAgain("ready")
        XCTAssertTrue(app.buttons["Previous branch"].waitForExistence(timeout: 60), "Both replies are kept")
        pause(20)
        app.scrollViews.matching(NSPredicate(format: "identifier BEGINSWITH 'chat-view-'")).firstMatch.swipeDown()
        pause(1)
        shot("120-ready-2-second-reply")
        XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'Practice sheet'")).firstMatch.exists)
    }

    // MARK: - Scrolling up while a reply arrives
    // Run many times over by the workflow: this froze the app up to build 59.

    /// The workflow reads the file and ends an app that hangs in the swipe, so
    /// that a freeze costs seconds and not minutes.
    private func scrollUpWhileItArrives() {
        XCTAssertTrue(app.buttons["Stop response"].waitForExistence(timeout: 15))
        pause(Double.random(in: 14...24))
        let mark = URL(fileURLWithPath: "/tmp/preview-swiping")
        try? Data().write(to: mark)
        let start = Date()
        app.scrollViews.matching(NSPredicate(format: "identifier BEGINSWITH 'chat-view-'")).firstMatch.swipeDown()
        let isThere = element("signed-in-root").exists
        let seconds = Date().timeIntervalSince(start)
        try? FileManager.default.removeItem(at: mark)
        print("SWIPE \(isThere && seconds < 25 ? "fine" : "frozen") \(Int(seconds))")
        XCTAssertTrue(isThere && seconds < 25, "The app froze")
        app.terminate()
    }

    func testRepeatScrollUpInANewChat() {
        launch(environment: ["PREVIEW_METER": "/tmp/preview-frames-now.txt"])
        if UIDevice.current.userInterfaceIdiom == .pad { element("new-chat-button").tap() }
        send(question)
        scrollUpWhileItArrives()
    }

    func testRepeatScrollUpAfterTryAgain() {
        launch(environment: ["PREVIEW_METER": "/tmp/preview-frames-now.txt"])
        if UIDevice.current.userInterfaceIdiom == .pad { element("new-chat-button").tap() }
        send(question)
        let again = app.buttons["regenerate-answer"]
        XCTAssertTrue(again.waitForExistence(timeout: 90))
        pause(1)
        again.tap()
        let confirm = app.buttons["response-regeneration-submit"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 5))
        confirm.tap()
        scrollUpWhileItArrives()
    }

    func test61TryAgainWhenTheFileIsGone() {
        tryAgain("file-gone")
        let reuse = app.buttons["response-regeneration-reuse-text"]
        pause(2)
        shot("120-file-gone-2-why")
        // Below the visible part in large text.
        if !reuse.exists { app.swipeUp(); pause(1); shot("120-file-gone-2-why-below") }
        XCTAssertTrue(reuse.waitForExistence(timeout: 10))
        reuse.tap()
        XCTAssertTrue(reuse.waitForNonExistence(timeout: 5))
        pause(1)
        shot("120-file-gone-3-text")
        XCTAssertEqual(draft.value as? String, "Which inversion is meant here, and how do I practise it?")
        XCTAssertFalse(app.buttons["Previous branch"].exists, "Nothing was sent")
    }

    func test62FoundInTheThinking() {
        launch("find")
        search("carousel")
        pause(1.5)
        app.buttons["search-conversation-preview-old-2"].tap()
        XCTAssertTrue(element("chat-transient-toast").waitForExistence(timeout: 10), "It says why nothing is marked")
        shot("121-in-the-thinking")
        XCTAssertTrue(element("chat-transient-toast").label.contains("in the thoughts"))
    }

    func test35ListAfterAnOldChat() {
        launch("find")
        search("vienna")
        pause(1.5)
        app.buttons["search-conversation-preview-old-2"].tap()
        pause(1.5)
        openList()
        pause(1)
        let clear = app.searchFields.firstMatch.buttons["Clear text"]
        if clear.exists { clear.tap() }
        pause(1)
        shot("96-list-top")
        let row = app.buttons["conversation-preview-old-2"]
        for _ in 0..<6 where !row.isHittable { app.swipeUp(velocity: .slow) }
        pause(0.6)
        shot("96-list-old-chat")
    }

    /// Run by the workflow on both builds, on the same machine.
    func testSearchSpeed() {
        launch("find", environment: ["PREVIEW_SEARCH_METER": "/tmp/preview-search.txt"])
        openList()
        let field = app.searchFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 8))
        field.tap()
        for words in ["lisbon", "vienna", "night train", "week 41", "lisbon", "vienna", "night train", "week 41"] {
            app.typeText(words)
            pause(2)
            app.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: words.count))
            pause(0.6)
        }
    }

    func test23SharedChat() {
        launch("shared-chat")
        pause(1.5)
        shot("73-shared-chat")
    }

    func test24ShareButtonOpensTheShareSheet() {
        launch("buttons", environment: ["PREVIEW_PAGE": "3"])
        app.buttons["main-19"].tap()
        let sheet = app.otherElements["ActivityListView"]
        let isOpen = sheet.waitForExistence(timeout: 10)
        shot("74-share-sheet")
        XCTAssertTrue(isOpen, "A share button in the shared style must still share")
    }

    func test25ChatNotLoaded() {
        launch("messages-failed")
        openSavedChat()
        XCTAssertTrue(app.buttons["Try again"].waitForExistence(timeout: 10))
        shot("75-chat-not-loaded")
    }

    func test30LoadAgain() {
        launch("newest-failed")
        openSavedChat()
        pause(1.5)
        openSavedChat("conversation-preview-1")
        pause(1.5)
        openSavedChat()
        let again = app.buttons["Load again"]
        XCTAssertTrue(again.waitForExistence(timeout: 10))
        pause(0.6)
        shot("76-newest-not-loaded")
        again.tap()
        XCTAssertTrue(again.waitForNonExistence(timeout: 10))
        pause(1)
        shot("76-loaded-again")
    }

    // MARK: - Pictures and files

    func test26PicturesInTheChat() {
        launch()
        openSavedChat("conversation-preview-4")
        let chat = app.scrollViews.matching(NSPredicate(format: "identifier BEGINSWITH 'chat-view-'")).firstMatch
        XCTAssertTrue(app.buttons.matching(identifier: "message-picture").firstMatch.waitForExistence(timeout: 10))
        pause(1.5)
        for page in 1 ... 5 {
            shot("80-pictures-\(page)")
            chat.swipeDown(velocity: .slow)
            pause(1.2)
        }
        shot("80-pictures-6")
    }

    func test27PictureOpensLarge() {
        launch()
        openSavedChat("conversation-preview-4")
        let pictures = app.buttons.matching(identifier: "message-picture")
        XCTAssertTrue(pictures.firstMatch.waitForExistence(timeout: 10))
        pause(1)
        // On a phone the chat can end below its last picture.
        app.scrollViews.matching(NSPredicate(format: "identifier BEGINSWITH 'chat-view-'")).firstMatch.swipeDown(velocity: .slow)
        pause(1.2)
        guard let picture = pictures.allElementsBoundByIndex.last(where: { $0.isHittable && $0.frame.midY > app.frame.height * 0.25 }) else {
            return XCTFail("No picture to tap")
        }
        picture.tap()
        let close = app.buttons["Close"].firstMatch
        XCTAssertTrue(close.waitForExistence(timeout: 10))
        pause(0.8)
        shot("81-picture-large")
        let large = app.images.matching(NSPredicate(format: "label BEGINSWITH 'Picture, '")).firstMatch
        XCTAssertTrue(large.exists)
        large.doubleTap()
        pause(1)
        shot("81-picture-zoomed")
        XCTAssertTrue(close.isHittable, "The way out stays while zoomed")
        large.doubleTap()
        pause(1)
        large.swipeDown(velocity: .fast)
        XCTAssertTrue(close.waitForNonExistence(timeout: 5), "A swipe down closes the picture")
        pause(0.8)
        shot("81-picture-closed")
        picture.tap()
        XCTAssertTrue(close.waitForExistence(timeout: 10))
        // It moves until the picture has slid in.
        pause(1)
        close.tap()
        XCTAssertTrue(close.waitForNonExistence(timeout: 5))
    }

    func test28SeveralPhotos() {
        launch()
        pickPhotos(3)
        pause(0.4)
        shot("83-uploading")
        let remove = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Remove photo-'"))
        XCTAssertTrue(remove.firstMatch.waitForExistence(timeout: 15))
        pause(5)
        shot("84-ready")
        XCTAssertEqual(remove.count, 3)
        remove.element(boundBy: 0).tap()
        pause(0.6)
        XCTAssertEqual(remove.count, 2, "A finished attachment can be taken out")
        shot("85-one-removed")
        openBox()
        app.typeText(question)
        element("composer-send").tap()
        pause(0.4)
        shot("86-just-sent")
        XCTAssertEqual(app.buttons.matching(identifier: "message-picture").count, 2)
        pause(4)
        shot("87-reply-arriving")
    }

    func test29UploadFails() {
        launch("upload-fails")
        pickPhotos(2)
        let retry = app.buttons["Try again"].firstMatch
        XCTAssertTrue(retry.waitForExistence(timeout: 20))
        pause(4)
        shot("88-upload-failed")
    }

    /// The system's own photo picker with the simulator's sample photos.
    private func pickPhotos(_ count: Int) {
        XCTAssertTrue(draft.waitForExistence(timeout: 10))
        element("attachment-menu").tap()
        app.buttons["attach-photo"].tap()
        let photos = app.images.matching(NSPredicate(format: "identifier == 'PXGGridLayout-Info' OR label BEGINSWITH 'Photo,'"))
        guard photos.firstMatch.waitForExistence(timeout: 20) else {
            note("picker", app.debugDescription)
            return XCTFail("The photo picker did not show photos")
        }
        pause(1)
        for index in 0 ..< count {
            photos.element(boundBy: index).coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            pause(0.3)
        }
        shot("82-picker")
        let add = app.buttons["Add"].firstMatch
        if !add.waitForExistence(timeout: 3) { note("picker", app.debugDescription) }
        add.tap()
    }

    private func note(_ name: String, _ text: String) {
        let attachment = XCTAttachment(string: text)
        attachment.name = "note-\(name)"
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func openList() {
        let opener = element("open-sidebar-button")
        if UIDevice.current.userInterfaceIdiom == .phone, opener.waitForExistence(timeout: 8) { opener.tap() }
    }

    private func openModels() {
        let model = element("execution-envelope")
        if !model.waitForExistence(timeout: 2) { draft.tap() }
        XCTAssertTrue(model.waitForExistence(timeout: 5))
        model.tap()
    }

    /// Run by the workflow on both builds, on the same machine.
    func testScrollLongChat() throws {
        let path = "/tmp/preview-frames-\(UUID().uuidString).txt"
        launch(environment: ["PREVIEW_METER": path])
        openSavedChat("conversation-preview-1")
        pause(3)
        let chat = app.scrollViews.matching(NSPredicate(format: "identifier BEGINSWITH 'chat-view-'")).firstMatch
        var spans: [(String, Date, Date)] = []
        let first = Date()
        for _ in 0..<12 { chat.swipeDown(velocity: .fast) }
        spans.append(("back", first, Date()))
        let second = Date()
        for _ in 0..<12 { chat.swipeUp(velocity: .fast) }
        spans.append(("again", second, Date()))
        shot("49-long-chat")
        pause(2)
        let frames = try String(contentsOfFile: path, encoding: .utf8).split(separator: "\n").compactMap { line -> (Double, Double)? in
            let parts = line.split(separator: " ").compactMap { Double($0) }
            return parts.count == 2 ? (parts[0], parts[1]) : nil
        }
        var report = ""
        for (name, start, end) in spans {
            let gaps = frames.filter { $0.0 >= start.timeIntervalSince1970 && $0.0 <= end.timeIntervalSince1970 }.map(\.1)
            XCTAssertGreaterThan(gaps.count, 100)
            let late = gaps.filter { $0 > 0.025 }
            let lost = late.reduce(0) { $0 + $1 - 1.0 / 60 }
            report += String(
                format: "%@ frames=%d late=%d lost_ms_per_s=%.1f worst_ms=%.0f from=%.2f to=%.2f %@\n",
                name, gaps.count, late.count, lost * 1_000 / end.timeIntervalSince(start), (gaps.max() ?? 0) * 1_000,
                start.timeIntervalSince1970, end.timeIntervalSince1970, (path as NSString).lastPathComponent
            )
        }
        let results = URL(fileURLWithPath: "/tmp/preview-scroll.txt")
        let earlier = (try? String(contentsOf: results, encoding: .utf8)) ?? ""
        try (earlier + report).write(to: results, atomically: true, encoding: .utf8)
    }

    // MARK: - Update check
    // The workflow runs the first on the released build and the second after
    // installing this build over it.

    func testUpdateA_SaveState() {
        launch("slow", keepsStore: true)
        openSavedChat()
        send(question)
        pause(2)
        openBox()
        app.typeText("Queued before the update")
        queueDraft()
        pause(1)
        openBox()
        app.typeText("Draft before the update")
        pause(2)
        shot("30-before-update")
        app.terminate()
    }

    func testUpdateB_StateSurvives() {
        launch(keepsStore: true)
        openSavedChat()
        pause(3)
        shot("31-after-update")
        XCTAssertEqual(draft.value as? String, "Draft before the update")
        let queued = app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "Queued before the update"))
        XCTAssertTrue(queued.firstMatch.waitForExistence(timeout: 5))
    }

    // MARK: - Helpers

    private var draft: XCUIElement { element("composer-draft") }

    /// Older iPad builds only take the tap on the words, not on the empty line.
    private func openBox() {
        draft.tap()
        if draft.value(forKey: "hasKeyboardFocus") as? Bool != true {
            draft.coordinate(withNormalizedOffset: CGVector(dx: 0.02, dy: 0.5)).tap()
        }
    }

    private func send(_ text: String) {
        XCTAssertTrue(draft.waitForExistence(timeout: 10))
        openBox()
        app.typeText(text)
        element("composer-send").tap()
    }

    /// Older builds keep the queue in the plus menu.
    private func queueDraft() {
        let button = element("composer-queue")
        if button.waitForExistence(timeout: 1) { return tapSpot(of: button) }
        // A slow machine can finish the reply before the words are typed.
        if !app.buttons["Stop response"].exists { return element("composer-send").tap() }
        element("attachment-menu").tap()
        let item = app.buttons["queue-follow-up"]
        if item.waitForExistence(timeout: 3) { item.tap() }
    }

    /// Taps where the button stands, as a finger does, also when the reply ends
    /// meanwhile and the button gets another name.
    private func tapSpot(of button: XCUIElement) {
        let frame = button.frame
        app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: frame.midX, dy: frame.midY)).tap()
    }

    private func openSavedChat(_ identifier: String = "conversation-preview-0") {
        let row = app.buttons[identifier]
        if !row.waitForExistence(timeout: 3) {
            let opener = element("open-sidebar-button")
            if opener.waitForExistence(timeout: 8) { opener.tap() }
        }
        XCTAssertTrue(row.waitForExistence(timeout: 8))
        row.tap()
        pause(1)
    }

    /// The one under the last reply on screen, once the chat has been drawn.
    private func lastButton(_ identifier: String) -> XCUIElement? {
        let buttons = app.buttons.matching(identifier: identifier)
        guard buttons.firstMatch.waitForExistence(timeout: 10) else { return nil }
        return buttons.allElementsBoundByIndex.last
    }

    private func waitForReply(containing text: String) {
        let reply = app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
        XCTAssertTrue(reply.waitForExistence(timeout: 90))
    }

    private func element(_ identifier: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }

    private func pause(_ seconds: TimeInterval) {
        Thread.sleep(forTimeInterval: seconds)
    }

    private func shot(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = "tour-\(name)"
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
