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

    private let room = ProcessInfo.processInfo.environment["PREVIEW_ROOM"] ?? ""

    private func launch(
        _ state: String = "ready", arguments: [String] = [], keepsStore: Bool = false, environment: [String: String] = [:]
    ) {
        app.launchArguments = ["-ui-test-fixtures", "-ui-preview"] + arguments
        app.launchEnvironment = ["PREVIEW_STATE": state, "PREVIEW_STORE": keepsStore ? "1" : "0", "PREVIEW_ROOM": room]
            .merging(environment) { $1 }
        app.launch()
        XCTAssertTrue(app.descendants(matching: .any)["signed-in-root"].waitForExistence(timeout: 60))
    }

    private let keyLog = ["PREVIEW_KEYLOG": "1"]
    private let keyFile = "/tmp/preview-keys.txt"

    /// Each key that reached the app, as "code:1" with Command and "code:0" without.
    private var arrived: [String] {
        (try? String(contentsOfFile: keyFile, encoding: .utf8))?.split(separator: "\n").map(String.init) ?? []
    }

    /// The simulator now and then delivers a key without its modifiers, mostly
    /// right after a launch or a return. Sends it until the app has seen it with
    /// Command held; only such a key says anything about the shortcut.
    private func sends(
        _ key: String, _ code: Int, flags: XCUIElement.KeyModifierFlags = .command, again: (() -> Void)? = nil
    ) -> Bool {
        for _ in 0..<5 {
            let before = arrived.count
            app.typeKey(key, modifierFlags: flags)
            pause(1)
            if arrived.dropFirst(before).contains("\(code):1") { return true }
            if let again { again() } else { touch() }
        }
        return false
    }

    /// Return has its own overload, and only that one delivers it.
    private func sendReturn() {
        app.typeKey(XCUIKeyboardKey.return, modifierFlags: .command)
        pause(1)
    }

    /// The app sees this one without Command, so only what it does counts.
    private func sendPeriod() {
        app.typeKey(".", modifierFlags: .command)
        pause(1)
    }

    private func touch(_ x: CGFloat = 0.7, _ y: CGFloat = 0.12) {
        app.coordinate(withNormalizedOffset: CGVector(dx: x, dy: y)).tap()
        pause(1)
    }

    private var stop: XCUIElement {
        app.buttons.matching(NSPredicate(format: "label == 'Stop response'")).firstMatch
    }

    func test88Keys() {
        XCUIDevice.shared.orientation = .landscapeLeft
        try? FileManager.default.removeItem(atPath: keyFile)
        launch("wide", environment: keyLog)
        XCTAssertTrue(draft.waitForExistence(timeout: 20))
        pause(1)
        touch()
        let sidebar = element("new-chat-button")
        let detail = element("chat-new-chat-button")
        if sidebar.exists && sidebar.isHittable {
            XCTAssertFalse(detail.exists)
            XCTAssertTrue(sends("s", 22, flags: [.command, .control]), "Ctrl-Cmd-S reaches the app")
        }
        pause(1)
        shot("hidden")
        XCTAssertTrue(detail.waitForExistence(timeout: 5), "Ctrl-Cmd-S shows the detail New chat")
        XCTAssertTrue(sends("f", 9), "Cmd-F reaches the app")
        shot("search")
        let search = app.searchFields.firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 5), "Cmd-F reveals search")
        if search.exists {
            app.typeText("Lisbon")
            XCTAssertTrue(String(describing: search.value).contains("Lisbon"))
        }
        app.terminate()

        launch("wide", environment: keyLog)
        XCTAssertTrue(draft.waitForExistence(timeout: 20))
        pause(1)
        touch()
        XCTAssertFalse(element("temporary-chat-button").exists, "A saved chat is open before Cmd-N")
        XCTAssertTrue(sends("n", 17), "Cmd-N reaches the app")
        XCTAssertTrue(element("temporary-chat-button").waitForExistence(timeout: 6), "Cmd-N opens a new chat")
        shot("new")
        let done = app.buttons["Done"].firstMatch
        XCTAssertTrue(sends(",", 54), "Cmd-comma reaches the app")
        XCTAssertTrue(done.waitForExistence(timeout: 5), "Cmd-comma opens Settings")
        shot("settings-by-key")
        if done.exists { done.tap() }
        pause(1)
        openBox()
        let before = draft.value as? String
        app.typeText("nsf,.")
        let typed = draft.value as? String ?? ""
        XCTAssertTrue(typed.hasSuffix("nsf,."), "No shortcut takes a letter from someone typing: \(String(describing: before)) \(typed)")
        XCTAssertFalse(done.exists)
        for _ in 0..<5 where !stop.exists {
            sendReturn()
            if !stop.waitForExistence(timeout: 4) {
                touch()
                openBox()
            }
        }
        XCTAssertTrue(stop.waitForExistence(timeout: 8), "Cmd-Return sends")
        shot("sent")
        sendPeriod()
        XCTAssertTrue(stop.waitForNonExistence(timeout: 6), "Cmd-period stops")
        shot("stopped")
        note("keys-typing", arrived.joined(separator: " "))
        app.terminate()
    }

    func test89BlockedKeys() {
        XCUIDevice.shared.orientation = .landscapeLeft
        try? FileManager.default.removeItem(atPath: keyFile)
        launchLocked(environment: keyLog)
        open()
        touch()
        openSavedChat()
        XCTAssertTrue(draft.waitForExistence(timeout: 20))
        pause(1)
        XCTAssertFalse(element("temporary-chat-button").exists, "A saved chat is open")
        openBox()
        app.typeText("Keep this draft")
        let newChat = element("new-chat-button")
        let sidebarShown = newChat.exists && newChat.isHittable
        func commands(_ place: String, again: @escaping () -> Void) {
            XCTAssertTrue(sends("n", 17, again: again), "Cmd-N arrives \(place)")
            XCTAssertTrue(sends("f", 9, again: again), "Cmd-F arrives \(place)")
            XCTAssertTrue(sends("s", 22, flags: [.command, .control], again: again), "Ctrl-Cmd-S arrives \(place)")
            XCTAssertTrue(sends(",", 54, again: again), "Cmd-comma arrives \(place)")
            // Sent, not required to arrive: neither is seen with Command here.
            sendReturn()
            sendPeriod()
        }
        func unchanged(_ place: String) {
            XCTAssertEqual(draft.value as? String, "Keep this draft", "The draft stays \(place)")
            XCTAssertFalse(element("temporary-chat-button").exists, "No new chat \(place)")
            XCTAssertEqual(newChat.exists && newChat.isHittable, sidebarShown, "The sidebar stays \(place)")
        }
        // Opened by hand: a Command the simulator drops would type into the draft.
        app.buttons["account-menu-button"].firstMatch.tap()
        let done = app.buttons["Done"].firstMatch
        XCTAssertTrue(done.waitForExistence(timeout: 5), "Settings opens")
        pause(1)
        commands("over Settings", again: { self.app.navigationBars["Settings"].firstMatch.tap() })
        shot("settings")
        XCTAssertTrue(done.exists, "Settings stays open")
        note("keys-settings", arrived.joined(separator: " "))
        if done.exists { done.tap() }
        pause(1)
        unchanged("behind Settings")

        XCUIDevice.shared.press(.home)
        pause(2)
        app.activate()
        XCTAssertTrue(unlock.waitForExistence(timeout: 10), "Lock on foreground")
        pause(1)
        touch(0.1, 0.12)
        let before = arrived.count
        commands("at the lock", again: { self.touch(0.1, 0.12) })
        shot("locked")
        XCTAssertTrue(unlock.exists && unlock.isHittable, "Commands stay behind the lock")
        note("keys-locked", arrived.dropFirst(before).joined(separator: " "))
        if unlock.exists { unlock.tap() }
        pause(2)
        XCTAssertFalse(done.exists, "No Settings after the lock")
        unchanged("behind the lock")
        shot("restored")
        touch()
        XCTAssertTrue(sends(",", 54), "Cmd-comma arrives after the lock")
        XCTAssertTrue(done.waitForExistence(timeout: 5), "The keys work again after the lock")
        app.terminate()
    }

    func test87Tablet() {
        let pad = UIDevice.current.userInterfaceIdiom == .pad
        if pad { XCUIDevice.shared.orientation = .landscapeLeft }
        launch("wide", environment: ["PREVIEW_VOICEOVER_MIC": "1", "PREVIEW_DICTATION_STATE": "denied"])
        if !pad { openSavedChat() }
        XCTAssertTrue(draft.waitForExistence(timeout: 20))
        pause(2)
        shot(pad ? "landscape" : "phone")
        if pad {
            XCUIDevice.shared.orientation = .portrait
            pause(2)
            shot("portrait")
        }
        let mic = app.buttons["voice-dictation-button"]
        if mic.waitForExistence(timeout: 4) {
            mic.tap()
            pause(1)
            shot("denied")
        }
        app.terminate()
        if pad {
            launch("wide", environment: ["PREVIEW_SPLIT": "1"])
            pause(2)
            shot("compact")
            if element("conversation-preview-0").exists && element("conversation-preview-0").isHittable {
                element("conversation-preview-0").tap()
                pause(1)
                shot("compact-detail")
            }
            app.terminate()
        }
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
        let opener = app.buttons.matching(NSPredicate(format: "identifier == 'open-sidebar-button' OR identifier == 'placeholder-open-sidebar'")).firstMatch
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
        XCTAssertTrue(app.buttons["Previous branch"].waitForExistence(timeout: 90), "Both replies are kept")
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
        let button = app.buttons["Submit"].firstMatch.frame
        note("answer", "button \(button) keyboard \(app.keyboards.firstMatch.frame)")
        XCTAssertLessThan(button.maxY, app.keyboards.firstMatch.frame.minY)
    }

    /// The same question where it is asked: under a reply in a chat.
    private func questionInTheChat() -> XCUIElement {
        launch("question")
        openSavedChat("conversation-preview-1")
        send("How should I plan the budget?")
        // The group around the choices has the same name.
        let answer = app.descendants(matching: .any).matching(NSPredicate(
            format: "label == 'Answer Which day suits you?' AND (elementType == %d OR elementType == %d)",
            XCUIElement.ElementType.textField.rawValue, XCUIElement.ElementType.textView.rawValue
        )).firstMatch
        XCTAssertTrue(answer.waitForExistence(timeout: 60))
        pause(2)
        return answer
    }

    func test23AnswerInTheChat() {
        let answer = questionInTheChat()
        shot("73-question")
        // On the iPad the message box still has the keyboard.
        answer.tap()
        pause(1.5)
        shot("73-question-keyboard")
        note("way-question", (try? String(contentsOfFile: "/tmp/preview-way.txt", encoding: .utf8)) ?? "")
        XCTAssertEqual(answer.value(forKey: "hasKeyboardFocus") as? Bool, true, "The first tap brings the keyboard")
        app.typeText("Sunday afternoon, if the weather is good")
        pause(0.8)
        shot("73-question-line")
        app.typeText(", otherwise one of the evenings next week, but not after nine, and please tell me the day before")
        pause(1.2)
        shot("73-question-lines")
        let button = app.buttons["Submit"].firstMatch.frame
        let edge = min(app.keyboards.firstMatch.frame.minY, draft.frame.minY)
        note("answer-in-chat", "field \(answer.frame)\nbutton \(button)\nkeyboard or box from \(edge)")
        XCTAssertLessThan(button.maxY, edge, "The answer and its button stand above the keyboard")
        XCTAssertLessThanOrEqual(answer.frame.maxY, button.minY + 2)
        // A tap beside it closes the keyboard of the message box as before.
        openBox()
        pause(1)
        XCTAssertTrue(app.keyboards.firstMatch.exists)
        let beside = app.buttons["Submit"].firstMatch
        beside.coordinate(withNormalizedOffset: CGVector(dx: 1, dy: 0.5)).withOffset(CGVector(dx: 60, dy: 0)).tap()
        pause(1.5)
        shot("73-question-closed")
        XCTAssertFalse(app.keyboards.firstMatch.exists)
    }

    /// More lines than there is room for: the page stays with the line being written.
    func test23TallAnswer() throws {
        try XCTSkipIf(UIDevice.current.userInterfaceIdiom == .pad, "Too many lines to type")
        let answer = questionInTheChat()
        answer.tap()
        pause(1.5)
        app.typeText(String(repeating: "Sunday afternoon would be fine if the weather is good and everyone has time. ", count: 8))
        pause(1.5)
        shot("73-tall-end")
        defer { note("way-tall", (try? String(contentsOfFile: "/tmp/preview-way.txt", encoding: .utf8)) ?? "") }
        let button = app.buttons["Submit"].firstMatch
        let edge = min(app.keyboards.firstMatch.frame.minY, draft.frame.minY)
        XCTAssertLessThan(button.frame.maxY, edge, "At its end the button is in sight")
        for _ in 0..<6 where answer.frame.minY < 150 {
            let from = app.coordinate(withNormalizedOffset: CGVector(dx: 0.97, dy: 0.25))
            from.press(forDuration: 0.05, thenDragTo: from.withOffset(CGVector(dx: 0, dy: 160)))
            pause(0.5)
        }
        answer.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: 60, dy: 14)).tap()
        pause(1.5)
        shot("73-tall-first-line")
        app.typeText(" and one more line, right here at the beginning of the answer, so that it grows")
        pause(1.5)
        shot("73-tall-first-line-longer")
        note("tall-answer", "field \(answer.frame)\nbutton \(button.frame)\nkeyboard or box from \(edge)")
        XCTAssertGreaterThan(answer.frame.minY, 90, "The line being written stays in sight")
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
        launch("find")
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
    /// Face ID opens it, and answers no on the return, so the lock can be seen.
    private func launchLocked(_ faceID: String = "yes,no", environment: [String: String] = [:]) {
        app.launchArguments = ["-ui-test-fixtures", "-ui-preview", "-librechat.local-app-lock", "YES"]
        app.launchEnvironment = ["PREVIEW_STATE": "ready", "PREVIEW_STORE": "0", "PREVIEW_BANNER": "1", "PREVIEW_FACEID": faceID, "PREVIEW_ROOM": room]
            .merging(environment) { $1 }
        app.launch()
        let root = element("signed-in-root")
        for _ in 0..<60 where !unlock.exists && !root.exists { pause(1) }
    }

    private func open() {
        if !element("signed-in-root").waitForExistence(timeout: 5), unlock.exists { unlock.tap() }
        XCTAssertTrue(element("signed-in-root").waitForExistence(timeout: 20))
        XCTAssertTrue(draft.waitForExistence(timeout: 20))
        pause(1)
    }

    /// Out to the app switcher and back, with what is open.
    private func leaveAndReturn(_ name: String, check: () -> Void = {}) {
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
        pause(1)
        unlock.tap()
        XCTAssertTrue(unlock.waitForNonExistence(timeout: 20))
        pause(1.5)
        shot("\(name)-4-unlocked")
        check()
        app.terminate()
    }

    func test50LockedAtTheStart() {
        launchLocked("no")
        shot("110-start")
        XCTAssertTrue(unlock.exists)
        XCTAssertFalse(element("server-banner").exists)
        pause(3)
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
        leaveAndReturn("112-settings") { XCTAssertTrue(app.buttons["Done"].firstMatch.exists, "The settings are still open") }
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

    // MARK: - Back where one was

    private var chat: XCUIElement {
        app.scrollViews.matching(NSPredicate(format: "identifier BEGINSWITH 'chat-view-'")).firstMatch
    }

    /// The first message that reaches the screen, and where it starts.
    private func place() -> (message: String, top: CGFloat)? {
        let screen = app.frame
        return app.otherElements.matching(NSPredicate(format: "identifier BEGINSWITH 'message-'")).allElementsBoundByIndex
            .map { ($0.identifier, $0.frame) }
            .filter { $0.1.maxY > screen.minY + 160 && $0.1.minY < screen.maxY - 200 && $0.1.height > 30 }
            .min { $0.1.minY < $1.1.minY }
            .map { ($0.0, $0.1.minY) }
    }

    private func scrollToTheMiddle() {
        // With the keyboard and a photo, the box covers the middle of the chat.
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.345)).press(
            forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.9))
        )
        pause(0.5)
        for _ in 0..<2 { chat.swipeDown(); pause(0.4) }
        pause(1.5)
    }

    private func isAtTheSamePlace(as before: (message: String, top: CGFloat)?, _ name: String) {
        var after = place()
        // A slow machine still draws, or is still on the way there.
        for _ in 0..<15 {
            let earlier = after
            pause(2)
            after = place()
            if let after, after.message == earlier?.message, after.top == earlier?.top { break }
        }
        let way = (try? String(contentsOfFile: "/tmp/preview-way.txt", encoding: .utf8)) ?? ""
        note("place-\(name)", "before \(String(describing: before))\nafter \(String(describing: after))\n\(way)")
        XCTAssertEqual(before?.message, after?.message)
        XCTAssertEqual(before?.top ?? 0, after?.top ?? 999, accuracy: 12)
    }

    private func attachRecentPhoto() {
        element("attachment-menu").press(forDuration: 1)
        let all = app.buttons["all-photos"]
        XCTAssertTrue(all.waitForExistence(timeout: 5))
        let photos = app.images.matching(NSPredicate(format: "identifier == 'PXGGridLayout-Info' OR label BEGINSWITH 'Photo,'"))
        XCTAssertTrue(photos.firstMatch.waitForExistence(timeout: 30))
        let understood = app.buttons["OK"].firstMatch
        if understood.waitForExistence(timeout: 3) { understood.tap() }
        pause(1)
        photos.element(boundBy: 0).coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        XCTAssertTrue(photo.waitForExistence(timeout: 30))
        pause(2)
    }

    private var photo: XCUIElement {
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Remove photo-'")).firstMatch
    }

    func test70BackToTheMessage() {
        launchLocked("yes"); open()
        openSavedChat()
        attachRecentPhoto()
        openBox()
        app.typeText("What is on this picture?")
        pause(1)
        let before = place()
        shot("130-message-1-before")
        XCUIDevice.shared.press(.home)
        pause(3)
        app.activate()
        XCTAssertTrue(chat.waitForExistence(timeout: 15), "Face ID is asked for without a tap")
        pause(1.5)
        shot("130-message-2-back")
        XCTAssertEqual(chat.identifier, "chat-view-preview-0")
        XCTAssertEqual(draft.value as? String, "What is on this picture?")
        XCTAssertTrue(photo.exists)
        isAtTheSamePlace(as: before, "message")
        app.terminate()
    }

    func test71BackToThePlace() {
        launchLocked("yes"); open()
        openSavedChat("conversation-preview-1")
        scrollToTheMiddle()
        let before = place()
        shot("131-place-1-before")
        XCUIDevice.shared.press(.home)
        pause(3)
        app.activate()
        XCTAssertTrue(chat.waitForExistence(timeout: 15))
        pause(2)
        shot("131-place-2-back")
        isAtTheSamePlace(as: before, "back")
        app.terminate()
    }

    /// iOS closes apps that are not used for a while.
    func test72BackAfterTheAppWasClosed() {
        launchLocked("yes", environment: ["PREVIEW_STORE": "new"]); open()
        openSavedChat("conversation-preview-1")
        attachRecentPhoto()
        openBox()
        app.typeText("Which week was the worst?")
        pause(1)
        scrollToTheMiddle()
        let before = place()
        shot("132-closed-1-before")
        XCUIDevice.shared.press(.home)
        // iOS writes down the place of the window by itself.
        pause(10)
        app.terminate()
        pause(1)
        app.launchEnvironment["PREVIEW_STORE"] = "1"
        app.launch()
        XCTAssertTrue(chat.waitForExistence(timeout: 60))
        shot("132-closed-2-first")
        pause(4)
        shot("132-closed-3-back")
        XCTAssertEqual(chat.identifier, "chat-view-preview-1")
        XCTAssertEqual(draft.value as? String, "Which week was the worst?")
        XCTAssertTrue(photo.exists)
        isAtTheSamePlace(as: before, "closed")
        app.terminate()
    }

    /// The end of a chat is a place too, and an open keyboard is none.
    func test73BackToTheEndAfterTheAppWasClosed() {
        launchLocked("yes", environment: ["PREVIEW_STORE": "new"]); open()
        openSavedChat()
        pause(3)
        shot("133-end-1-before")
        let before = place()
        XCUIDevice.shared.press(.home)
        // iOS writes down the place of the window by itself.
        pause(10)
        app.terminate()
        pause(1)
        app.launchEnvironment["PREVIEW_STORE"] = "1"
        app.launch()
        XCTAssertTrue(chat.waitForExistence(timeout: 60))
        pause(3)
        shot("133-end-2-back")
        XCTAssertEqual(chat.identifier, "chat-view-preview-0")
        isAtTheSamePlace(as: before, "end")
        app.terminate()
    }

    /// The last buttons of the chat stand above the message box, whatever it holds.
    func test79EndAboveTheBox() {
        launchLocked("yes", environment: ["PREVIEW_STORE": "new"]); open()
        // The test before can have left this chat open further up.
        openSavedChat("conversation-preview-2")
        pause(1)
        openSavedChat("conversation-preview-1")
        pause(2)
        endIsAboveTheBox("open")
        attachRecentPhoto()
        endIsAboveTheBox("photo")
        openBox()
        pause(1)
        endIsAboveTheBox("keyboard")
        app.typeText("Which week was the worst, and what did we pay for the hotel, the food and the trams in it?")
        pause(1)
        endIsAboveTheBox("words")
        XCUIDevice.shared.press(.home)
        // iOS writes down the place of the window by itself.
        pause(10)
        app.terminate()
        pause(1)
        app.launchEnvironment["PREVIEW_STORE"] = "1"
        app.launch()
        XCTAssertTrue(chat.waitForExistence(timeout: 60))
        XCTAssertTrue(photo.waitForExistence(timeout: 30))
        pause(3)
        endIsAboveTheBox("back")
        note("way-end", (try? String(contentsOfFile: "/tmp/preview-way.txt", encoding: .utf8)) ?? "")
        app.terminate()
    }

    private func endIsAboveTheBox(_ name: String) {
        shot("139-end-\(name)")
        let last = app.buttons.matching(NSPredicate(format: "label == 'Copy answer'")).allElementsBoundByIndex
            .map(\.frame).max { $0.maxY < $1.maxY } ?? .zero
        note("end-\(name)", "last \(last)\nbox \(draft.frame)\narrow \(app.buttons["jump-to-latest"].exists)")
        XCTAssertFalse(app.buttons["jump-to-latest"].exists, name)
        XCTAssertLessThan(last.maxY, draft.frame.minY, name)
        XCTAssertGreaterThan(last.maxY, draft.frame.minY - 260, name)
    }

    /// iOS closed the app: the box is as tall as while typing.
    func test82Quotes() {
        let quote = app.staticTexts.matching(NSPredicate(format: "value CONTAINS %@", "The market is five minutes")).firstMatch
        for phase in ["question", "reopened", "shared"] {
            if phase == "shared" { launch("shared-chat") }
            else {
                launch("quotes", environment: ["PREVIEW_STORE": phase == "question" ? "new" : "1"])
                let chat = element("chat-view-preview-0")
                if !chat.waitForExistence(timeout: 5) {
                    let row = app.buttons["conversation-preview-0"]
                    if !row.exists {
                        let opener = app.buttons.matching(NSPredicate(format: "identifier == 'open-sidebar-button' OR identifier == 'placeholder-open-sidebar'")).firstMatch
                        if opener.waitForExistence(timeout: 12), opener.isHittable { opener.tap() }
                    }
                    if !row.waitForExistence(timeout: 8) || !row.isHittable {
                        shot("before-scroll-\(phase)")
                        if !chat.exists {
                            app.coordinate(withNormalizedOffset: CGVector(dx: 0.45, dy: 0.76)).press(
                                forDuration: 0.1, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.45, dy: 0.49)))
                        }
                    }
                    if !chat.exists || (row.exists && row.isHittable) {
                        shot("list-\(phase)")
                        note("list-\(phase)", app.debugDescription)
                        guard row.waitForExistence(timeout: 8), row.isHittable else {
                            return XCTFail("Could not reach the saved question in Chats")
                        }
                        row.tap()
                    }
                }
            }
            XCTAssertTrue(quote.waitForExistence(timeout: 15))
            pause(2)
            shot(phase)
            app.terminate()
        }
    }

    func test83ListNoticesOfflineOnly() {
        launch("ready", environment: ["PREVIEW_STORE": "new"])
        openList()
        XCTAssertTrue(app.buttons["conversation-preview-0"].waitForExistence(timeout: 15))
        pause(1)
        app.terminate()

        launch("ready", arguments: ["-offline-fixture"], environment: ["PREVIEW_STORE": "1"])
        openList()
        XCTAssertTrue(app.buttons["conversation-preview-0"].waitForExistence(timeout: 15))
        let offlineNotice = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "No connection")).firstMatch
        XCTAssertTrue(offlineNotice.waitForExistence(timeout: 8))
        pause(1)
        shot("offline")
        app.terminate()
    }

    func test83ListNotices() {
        let isAfter = ProcessInfo.processInfo.environment["PREVIEW_LIST_NOTICES"] == "after"

        launch("list-empty", environment: ["PREVIEW_STORE": "0"])
        openList()
        XCTAssertTrue(app.staticTexts["No conversations yet"].waitForExistence(timeout: 15))
        pause(1)
        shot("empty")
        app.terminate()

        launch("list-fails", environment: ["PREVIEW_STORE": "0"])
        openList()
        let loadFailed = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "load chats")).firstMatch
        XCTAssertTrue(loadFailed.waitForExistence(timeout: 15))
        pause(1)
        shot("empty-failed")
        app.terminate()

        launch("ready", environment: ["PREVIEW_STORE": "new"])
        openList()
        XCTAssertTrue(app.buttons["conversation-preview-0"].waitForExistence(timeout: 15))
        pause(1)
        app.terminate()

        launch("ready", arguments: ["-offline-fixture"], environment: ["PREVIEW_STORE": "1"])
        openList()
        XCTAssertTrue(app.buttons["conversation-preview-0"].waitForExistence(timeout: 15))
        let offlineNotice = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "No connection")).firstMatch
        XCTAssertTrue(offlineNotice.waitForExistence(timeout: 8))
        pause(1)
        shot("offline")
        app.terminate()

        launch("list-fails-once", environment: ["PREVIEW_STORE": "1"])
        openList()
        XCTAssertTrue(app.buttons["conversation-preview-0"].waitForExistence(timeout: 15))
        let retryButton = app.buttons["refresh-chats"]
        let refreshingLabel = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Refreshing saved chats")).firstMatch
        if isAfter {
            XCTAssertTrue(retryButton.waitForExistence(timeout: 15))
            XCTAssertFalse(refreshingLabel.exists)
        } else {
            pause(2)
        }
        pause(1)
        shot("cached-failed")
        if isAfter {
            XCTAssertTrue(retryButton.isHittable)
            retryButton.tap()
            var cleared = false
            for _ in 0..<24 {
                if !retryButton.exists {
                    cleared = true
                    break
                }
                pause(0.5)
            }
            if !cleared {
                note("retry-still-shown", "frame=\(retryButton.frame) hittable=\(retryButton.isHittable) enabled=\(retryButton.isEnabled)\n\(app.debugDescription)")
            }
            XCTAssertTrue(cleared, "Retry should clear the failed-refresh notice")
            XCTAssertTrue(app.buttons["conversation-preview-0"].exists)
            XCTAssertFalse(refreshingLabel.exists)
            pause(1)
            shot("retried")
        }
        app.terminate()

        launch("list-fails", environment: ["PREVIEW_STORE": "1"])
        openList()
        XCTAssertTrue(app.buttons["conversation-preview-0"].waitForExistence(timeout: 15))
        if isAfter {
            XCTAssertTrue(retryButton.waitForExistence(timeout: 15))
        } else {
            pause(2)
        }
        let field = app.searchFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 8))
        for _ in 0..<4 where field.value(forKey: "hasKeyboardFocus") as? Bool != true {
            field.tap()
            pause(0.8)
        }
        app.typeText("sourdough")
        XCTAssertTrue(app.buttons["search-conversation-preview-0"].waitForExistence(timeout: 10))
        if isAfter {
            XCTAssertFalse(retryButton.exists)
        }
        pause(1)
        shot("search")
        app.terminate()
    }

    func test86VoiceStates() {
        let isAfter = ProcessInfo.processInfo.environment["PREVIEW_VOICE"] == "after"
        var lines: [String] = ["mode=\(isAfter ? "after" : "before")"]

        // Launch 1: Dictation sheet microphone permission denied.
        launch("ready", environment: [
            "PREVIEW_VOICEOVER_MIC": "1",
            "PREVIEW_DICTATION_STATE": "denied"
        ])
        let mic = app.buttons["voice-dictation-button"]
        XCTAssertTrue(mic.waitForExistence(timeout: 15))
        mic.tap()
        XCTAssertTrue(element("voice-dictation-error").waitForExistence(timeout: 10))
        pause(0.6)
        shot("voice-dictation-denied")
        let openSettingsExists = app.buttons["Open Settings"].exists
        let deniedRetryExists = app.buttons["Try again"].exists
        lines.append("deniedOpenSettings=\(openSettingsExists) deniedTryAgain=\(deniedRetryExists)")
        XCTAssertTrue(openSettingsExists)
        if isAfter {
            XCTAssertTrue(deniedRetryExists, "Permission denied sheet should also offer Try again")
        }
        app.terminate()

        // Launch 2: Dictation sheet retryable transcription failure.
        launch("ready", environment: [
            "PREVIEW_VOICEOVER_MIC": "1",
            "PREVIEW_DICTATION_STATE": "retry"
        ])
        XCTAssertTrue(mic.waitForExistence(timeout: 15))
        mic.tap()
        XCTAssertTrue(element("voice-dictation-error").waitForExistence(timeout: 10))
        pause(0.6)
        shot("voice-dictation-failed")
        let unifiedRetryExists = app.buttons["Try again"].exists
        let oldRetryExists = app.buttons["Retry transcription"].exists
        lines.append("failedTryAgain=\(unifiedRetryExists) failedOldRetry=\(oldRetryExists)")
        if isAfter {
            XCTAssertTrue(unifiedRetryExists, "Failed transcription sheet should use Try again")
        }
        app.terminate()

        // Launch 3: ReadAloudBar preparing state (2 stop buttons before -> 1 stop button after).
        launch("ready", environment: [
            "PREVIEW_VOICEOVER_MIC": "1",
            "PREVIEW_TTS_MODE": "preparing"
        ])
        openSavedChat()
        guard let readButtonPrep = lastButton("read-answer-aloud") else {
            return XCTFail("Read aloud button should exist under reply")
        }
        readButtonPrep.tap()
        let player = element("read-aloud-player")
        XCTAssertTrue(player.waitForExistence(timeout: 10))
        pause(0.6)
        shot("voice-readaloud-preparing")
        let toggleInPrep = app.buttons["read-aloud-toggle"].exists
        let stopInPrep = app.buttons["read-aloud-stop"].exists
        lines.append("prepToggleExists=\(toggleInPrep) prepStopExists=\(stopInPrep)")
        XCTAssertTrue(stopInPrep)
        if isAfter {
            XCTAssertFalse(toggleInPrep, "Preparing ReadAloudBar must not show a duplicate stop toggle button")
        }
        app.terminate()

        // Launch 4: ReadAloudBar error state (Try again height < 44pt before -> >= 44pt after).
        launch("ready", environment: [
            "PREVIEW_VOICEOVER_MIC": "1",
            "PREVIEW_TTS_MODE": "failed"
        ])
        openSavedChat()
        guard let readButtonFail = lastButton("read-answer-aloud") else {
            return XCTFail("Read aloud button should exist under reply")
        }
        readButtonFail.tap()
        let retry = app.buttons["read-aloud-retry"]
        XCTAssertTrue(retry.waitForExistence(timeout: 15))
        pause(0.6)
        shot("voice-readaloud-error")
        lines.append("readAloudRetry=\(Int(retry.frame.width.rounded()))x\(Int(retry.frame.height.rounded()))")
        if isAfter {
            XCTAssertGreaterThanOrEqual(retry.frame.height, 43.5, "ReadAloudBar Try again should be at least 44pt tall")
        }
        app.terminate()

        note("voice-states", lines.joined(separator: "\n"))
    }

    func test85VoiceOverTouchAreas() {
        let isAfter = ProcessInfo.processInfo.environment["PREVIEW_VOICEOVER"] == "after"
        var lines: [String] = ["mode=\(isAfter ? "after" : "before")"]

        // Launch 1: composer dictation mic + top cache repair notice, then ComposerNotice error.
        launch("refused", environment: [
            "PREVIEW_VOICEOVER_MIC": "1",
            "PREVIEW_CACHE_NOTICE": "Saved offline chats could not be read."
        ])
        XCTAssertTrue(draft.waitForExistence(timeout: 15))
        let mic = app.buttons["voice-dictation-button"]
        XCTAssertTrue(mic.waitForExistence(timeout: 10), "Dictation button should appear when speech-to-text is enabled")
        let cacheNotice = element("cache-repair-notice")
        XCTAssertTrue(cacheNotice.waitForExistence(timeout: 10), "Cache repair notice should appear at top")
        pause(0.8)
        shot("vo-mic-and-cache")

        let cacheDismiss = isAfter
            ? app.buttons["Dismiss notice"].firstMatch
            : app.buttons["Dismiss"].firstMatch
        let cacheDismissSize = cacheDismiss.exists
            ? "\(Int(cacheDismiss.frame.width.rounded()))x\(Int(cacheDismiss.frame.height.rounded()))"
            : "missing"
        lines.append("mic=\(Int(mic.frame.width.rounded()))x\(Int(mic.frame.height.rounded()))")
        lines.append("cacheDismissExists=\(cacheDismiss.exists) frame=\(cacheDismissSize)")
        if isAfter {
            XCTAssertGreaterThanOrEqual(mic.frame.width, 43.5)
            XCTAssertGreaterThanOrEqual(mic.frame.height, 43.5)
            XCTAssertTrue(cacheDismiss.exists, "Cache repair notice must expose Dismiss notice button")
            XCTAssertGreaterThanOrEqual(cacheDismiss.frame.width, 43.5)
            XCTAssertGreaterThanOrEqual(cacheDismiss.frame.height, 43.5)
            cacheDismiss.tap()
            XCTAssertTrue(cacheNotice.waitForNonExistence(timeout: 4), "Dismiss notice should close cache repair notice")
        }

        // Trigger ComposerNotice via refused send so its dismiss button appears above the composer.
        send("Check notice")
        let noticeDismiss = app.buttons["Dismiss error"].firstMatch
        XCTAssertTrue(noticeDismiss.waitForExistence(timeout: 15), "ComposerNotice dismiss button should appear")
        if app.keyboards.firstMatch.exists {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3)).tap()
            pause(0.6)
        }
        pause(0.6)
        shot("vo-composer-notice")
        lines.append("composerNoticeDismiss=\(Int(noticeDismiss.frame.width.rounded()))x\(Int(noticeDismiss.frame.height.rounded()))")
        if isAfter {
            XCTAssertGreaterThanOrEqual(noticeDismiss.frame.width, 43.5)
            XCTAssertGreaterThanOrEqual(noticeDismiss.frame.height, 43.5)
            noticeDismiss.tap()
            XCTAssertTrue(noticeDismiss.waitForNonExistence(timeout: 4))
        }
        app.terminate()

        // Launch 2: ChatTransientToast above composer.
        launch("ready", environment: [
            "PREVIEW_VOICEOVER_MIC": "1",
            "PREVIEW_TOAST": "Attach your files again for this chat."
        ])
        XCTAssertTrue(draft.waitForExistence(timeout: 15))
        let toast = element("chat-transient-toast")
        XCTAssertTrue(toast.waitForExistence(timeout: 15), "Transient toast should appear above composer")
        pause(1.8)
        shot("vo-transient-toast")
        let toastDismiss = isAfter
            ? app.buttons["Dismiss notice"].firstMatch
            : app.buttons["Dismiss"].firstMatch
        let toastDismissSize = toastDismiss.exists
            ? "\(Int(toastDismiss.frame.width.rounded()))x\(Int(toastDismiss.frame.height.rounded()))"
            : "missing"
        lines.append("toastDismissExists=\(toastDismiss.exists) frame=\(toastDismissSize)")
        if isAfter {
            XCTAssertTrue(toastDismiss.exists, "Transient toast must expose Dismiss notice button")
            XCTAssertGreaterThanOrEqual(toastDismiss.frame.width, 43.5)
            XCTAssertGreaterThanOrEqual(toastDismiss.frame.height, 43.5)
            toastDismiss.tap()
            XCTAssertTrue(toast.waitForNonExistence(timeout: 4), "Dismiss notice should close transient toast")
        }
        app.terminate()

        // Launch 3 (negative case): locked app hides chat, toast, and notices from accessibility.
        launchLocked("no", environment: [
            "PREVIEW_CACHE_NOTICE": "Saved offline chats could not be read.",
            "PREVIEW_TOAST": "Attach your files again for this chat."
        ])
        XCTAssertTrue(unlock.waitForExistence(timeout: 15), "App should remain locked when Face ID is declined")
        let lockedTexts = app.staticTexts.allElementsBoundByIndex.map(\.label).filter { $0 != "Unlock" }
        lines.append("lockedTexts=\(lockedTexts.joined(separator: ","))")
        lines.append("lockedDraftExists=\(draft.exists) lockedToastExists=\(toast.exists) lockedCacheExists=\(cacheNotice.exists)")
        XCTAssertEqual(lockedTexts, ["LibreChat is locked"], "Nothing from a chat may appear in accessibility while locked")
        XCTAssertFalse(draft.exists)
        XCTAssertFalse(toast.exists)
        XCTAssertFalse(cacheNotice.exists)
        app.terminate()

        note("voiceover-targets", lines.joined(separator: "\n"))
    }

    func test84Settings() {
        let isAfter = ProcessInfo.processInfo.environment["PREVIEW_SETTINGS"] == "after"
        let baseEnv = [
            "PREVIEW_STORE": "0",
            "PREVIEW_USER_EMAIL": "alex@example.com",
            "PREVIEW_SERVER_NAME": "chat.example.org"
        ]

        // 1. Everyday user account: first screen and scroll distance to Sign out.
        launch("ready", environment: baseEnv)
        openList()
        let accountButton = app.buttons["account-menu-button"].firstMatch
        XCTAssertTrue(accountButton.waitForExistence(timeout: 15))
        accountButton.tap()
        XCTAssertTrue(app.buttons["Done"].firstMatch.waitForExistence(timeout: 10))
        pause(1)
        shot("settings-top")

        if isAfter {
            let lock = app.switches["Require device authentication"].firstMatch
            let haptics = app.switches["settings-haptics"].firstMatch
            XCTAssertTrue(lock.waitForExistence(timeout: 5), "Device lock should be near the top of Settings")
            XCTAssertTrue(haptics.waitForExistence(timeout: 5), "Haptics should be near the top of Settings")
        }

        let signOut = app.buttons["settings-sign-out"].firstMatch
        var standardSwipes = 0
        while !(signOut.exists && signOut.isHittable) && standardSwipes < 20 {
            app.swipeUp()
            standardSwipes += 1
        }
        XCTAssertTrue(signOut.exists && signOut.isHittable, "Sign out should remain reachable")
        pause(0.8)
        shot("settings-bottom")
        note("settings-swipes", "standard=\(standardSwipes)")
        app.terminate()

        // 2. Full-featured admin account: top/bottom plus every subpage reachability.
        var fullEnv = baseEnv
        fullEnv["PREVIEW_SETTINGS_FULL"] = "1"
        fullEnv["PREVIEW_USER_ROLE"] = "ADMIN"
        launch("ready", environment: fullEnv)
        openList()
        XCTAssertTrue(accountButton.waitForExistence(timeout: 15))
        accountButton.tap()
        XCTAssertTrue(app.buttons["Done"].firstMatch.waitForExistence(timeout: 10))
        pause(1.2)
        shot("settings-full-top")

        var fullSwipes = 0
        while !(signOut.exists && signOut.isHittable) && fullSwipes < 30 {
            app.swipeUp()
            fullSwipes += 1
        }
        XCTAssertTrue(signOut.exists && signOut.isHittable, "Sign out should remain reachable on a full account")
        pause(0.8)
        shot("settings-full-bottom")
        note("settings-full-swipes", "full=\(fullSwipes)")

        if isAfter {
            func openSubpage(
                _ id: String,
                title: String,
                expectTexts: [String],
                shotName: String,
                extraCheck: ((XCUIApplication) -> Void)? = nil
            ) {
                let settingsNavBar = app.navigationBars["Settings"].firstMatch
                let row = app.buttons[id].firstMatch
                func isClearOfNavBar() -> Bool {
                    guard row.exists && row.isHittable else { return false }
                    let topClearance = settingsNavBar.exists ? settingsNavBar.frame.maxY + 8 : app.frame.height * 0.2
                    return row.frame.minY >= topClearance && row.frame.maxY <= app.frame.height - 20
                }
                for _ in 0..<10 where !isClearOfNavBar() {
                    if row.exists, row.frame.minY < (settingsNavBar.exists ? settingsNavBar.frame.maxY + 8 : app.frame.height * 0.2) {
                        app.swipeDown(velocity: .slow)
                    } else {
                        app.swipeDown()
                    }
                }
                for _ in 0..<10 where !isClearOfNavBar() { app.swipeUp(velocity: .slow) }
                XCTAssertTrue(row.exists && row.isHittable, "Expected settings row \(id)")
                row.tap()
                let navBar = app.navigationBars[title].firstMatch
                XCTAssertTrue(navBar.waitForExistence(timeout: 8), "Expected navigation bar \(title)")
                pause(1)
                shot(shotName)
                for label in expectTexts {
                    let match = app.descendants(matching: .any)
                        .matching(NSPredicate(format: "label CONTAINS[c] %@ OR identifier == %@", label, label))
                        .firstMatch
                    for _ in 0..<5 where !match.exists { app.swipeUp(velocity: .slow) }
                    XCTAssertTrue(match.waitForExistence(timeout: 5), "Expected '\(label)' in \(title)")
                }
                extraCheck?(app)
                let back = navBar.buttons["Settings"].exists ? navBar.buttons["Settings"].firstMatch : navBar.buttons.firstMatch
                XCTAssertTrue(back.waitForExistence(timeout: 5), "Expected Back button in \(title)")
                back.tap()
                XCTAssertTrue(app.navigationBars["Settings"].firstMatch.waitForExistence(timeout: 5))
                pause(0.5)
            }

            openSubpage("settings-data-controls", title: "Data controls",
                        expectTexts: ["Archived chats", "Import conversations", "settings-clear-cache"],
                        shotName: "subpage-data-controls")
            openSubpage("settings-models-ai", title: "Models & AI",
                        expectTexts: ["Memory", "Skills", "Provider credentials", "MCP connections"],
                        shotName: "subpage-models-ai")
            openSubpage("settings-automations", title: "Automations",
                        expectTexts: ["Response review", "Agent events", "Event connections", "Schedules"],
                        shotName: "subpage-automations") { app in
                // Verify pushing a child page and returning keeps discovered rows stable.
                let schedulesRow = app.buttons["Schedules"].firstMatch
                XCTAssertTrue(schedulesRow.waitForExistence(timeout: 5))
                schedulesRow.tap()
                let schedulesBar = app.navigationBars["Schedules"].firstMatch
                XCTAssertTrue(schedulesBar.waitForExistence(timeout: 8), "Expected Schedules screen")
                let backToAutomations = schedulesBar.buttons["Automations"].exists
                    ? schedulesBar.buttons["Automations"].firstMatch
                    : schedulesBar.buttons.firstMatch
                XCTAssertTrue(backToAutomations.waitForExistence(timeout: 5))
                backToAutomations.tap()
                XCTAssertTrue(app.navigationBars["Automations"].firstMatch.waitForExistence(timeout: 8))
                for label in ["Response review", "Agent events", "Event connections", "Schedules"] {
                    XCTAssertTrue(app.buttons[label].firstMatch.exists, "Row '\(label)' should stay visible after returning from Schedules")
                }
            }
            openSubpage("settings-integrations", title: "Integrations",
                        expectTexts: ["Discord", "Slack"],
                        shotName: "subpage-integrations")
        }
        app.terminate()

        // 3. Offline negative check (after): server-only hubs disabled, Data controls and local clear stay reachable.
        if isAfter {
            var seedEnv = baseEnv
            seedEnv["PREVIEW_STORE"] = "new"
            launch("ready", environment: seedEnv)
            openList()
            XCTAssertTrue(app.buttons["conversation-preview-0"].waitForExistence(timeout: 15))
            app.terminate()

            var offlineEnv = baseEnv
            offlineEnv["PREVIEW_STORE"] = "1"
            launch("ready", arguments: ["-offline-fixture"], environment: offlineEnv)
            openList()
            XCTAssertTrue(accountButton.waitForExistence(timeout: 15))
            accountButton.tap()
            XCTAssertTrue(app.buttons["Done"].firstMatch.waitForExistence(timeout: 10))
            pause(0.8)
            let dataControls = app.buttons["settings-data-controls"].firstMatch
            for _ in 0..<10 where !(dataControls.exists && dataControls.isHittable) { app.swipeUp() }
            XCTAssertTrue(dataControls.exists && dataControls.isEnabled, "Data controls must stay enabled offline")
            let automations = app.buttons["settings-automations"].firstMatch
            let integrations = app.buttons["settings-integrations"].firstMatch
            if automations.exists { XCTAssertFalse(automations.isEnabled, "Automations must be disabled offline") }
            if integrations.exists { XCTAssertFalse(integrations.isEnabled, "Integrations must be disabled offline") }
            dataControls.tap()
            let navBar = app.navigationBars["Data controls"].firstMatch
            XCTAssertTrue(navBar.waitForExistence(timeout: 8))
            let clearCache = element("settings-clear-cache")
            for _ in 0..<5 where !clearCache.exists { app.swipeUp(velocity: .slow) }
            XCTAssertTrue(clearCache.waitForExistence(timeout: 5), "Delete saved data must remain reachable offline")
            app.terminate()
        }
    }

    func test81Sizes() {
        launch("sizes")
        openSavedChat("conversation-preview-1")
        let thinking = element("composer-thinking-button")
        XCTAssertTrue(thinking.waitForExistence(timeout: 20))
        pause(1)
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.7, dy: 0.23)).press(
            forDuration: 0.08, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.7, dy: 0.52)))
        pause(1)
        shot("draft")
        let target = element("execution-envelope")
        let send = element("composer-send")
        func check(_ buttons: [XCUIElement]) {
            for button in buttons {
                XCTAssertTrue(button.exists)
                guard button.exists else { continue }
                print("BOX \(button.identifier) \(button.frame)")
                XCTAssertGreaterThanOrEqual(button.frame.width, 43.9)
                XCTAssertGreaterThanOrEqual(button.frame.height, 43.9)
                XCTAssertTrue(app.frame.contains(button.frame))
                XCTAssertTrue(button.isHittable)
            }
            for (a, b) in zip(buttons, buttons.dropFirst()) where a.exists && b.exists {
                XCTAssertFalse(a.frame.insetBy(dx: 0.5, dy: 0.5).intersects(b.frame))
            }
        }
        check([target, thinking, send])
        openBox()
        pause(1)
        shot("reply")
        check([target, thinking, send, element("composer-queue")])
        XCTAssertTrue(draft.value as? String == "Plan a weekend.\nTwo nights.\nNo car.")
    }

    func test80BoxAfterTheAppWasClosed() {
        let texts = [
            "Which week was the worst?",
            "Which week was the worst, and what did we pay for the hotel, the food and the trams in it?",
            "Which week was the worst, and what did we pay for the hotel, the food and the trams in it? And what would it cost to stay for a whole week, with a car and a dinner out on each of the days?",
            "One\nTwo\nThree\n"
        ]
        for (number, text) in texts.enumerated() {
            launchLocked("yes", environment: ["PREVIEW_STORE": "new"]); open()
            openSavedChat("conversation-preview-1")
            openBox()
            app.typeText(text)
            pause(1)
            // A slow machine can still be typing.
            for _ in 0..<20 where draft.value as? String != text { pause(0.5) }
            let typed = draft.frame
            shot("171-box-\(number)-typed")
            XCUIDevice.shared.press(.home)
            pause(10)
            app.terminate()
            pause(1)
            app.launchEnvironment["PREVIEW_STORE"] = "1"
            app.launch()
            XCTAssertTrue(chat.waitForExistence(timeout: 60))
            pause(4)
            shot("171-box-\(number)-back")
            note("box-\(number)", "typed \(typed)\nback \(draft.frame)")
            XCTAssertEqual(draft.value as? String, text)
            XCTAssertEqual(draft.frame.height, typed.height, accuracy: 1, text)
            app.terminate()
        }
    }

    func test74NoPasscode() {
        launch(environment: ["PREVIEW_FACEID": "none"])
        openList()
        app.buttons["account-menu-button"].firstMatch.tap()
        let lock = app.switches["Require device authentication"].firstMatch
        for _ in 0..<12 where !(lock.exists && lock.isHittable) { app.swipeUp(velocity: .slow) }
        // The reason comes below the switch, so it needs room there.
        if lock.frame.midY > app.frame.height * 0.6 {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.6)).press(
                forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.35))
            )
            pause(1)
        }
        shot("134-no-passcode-1")
        lock.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
        pause(1.5)
        shot("134-no-passcode-2-why")
        XCTAssertEqual(lock.value as? String, "0")
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'no passcode'")).firstMatch.exists)
    }

    /// The codes are shown once, while the sign-in is not finished.
    func test75LockOverTwoFactorCodes() {
        launchLocked("yes,no", environment: ["PREVIEW_STATE": "two-factor"]); open()
        openList()
        app.buttons["account-menu-button"].firstMatch.tap()
        let out = app.buttons["settings-sign-out"].firstMatch
        for _ in 0..<14 where !(out.exists && out.isHittable) { app.swipeUp() }
        out.tap()
        let email = app.textFields["Email"].firstMatch
        XCTAssertTrue(email.waitForExistence(timeout: 20))
        email.tap(); app.typeText("alex@example.com")
        let password = app.secureTextFields["Password"].firstMatch
        password.tap(); app.typeText("sample-only\n")
        let setUp = app.buttons["Set up authenticator"].firstMatch
        XCTAssertTrue(setUp.waitForExistence(timeout: 20))
        pause(1)
        shot("135-codes-0-start")
        setUp.tap()
        let code = app.textFields["Authentication code"].firstMatch
        XCTAssertTrue(code.waitForExistence(timeout: 10))
        code.tap(); app.typeText("123456")
        shot("135-codes-0-key")
        app.buttons["Verify"].firstMatch.tap()
        let codes = app.descendants(matching: .any).matching(NSPredicate(format: "label == 'Backup codes'")).firstMatch
        XCTAssertTrue(codes.waitForExistence(timeout: 10))
        pause(1)
        leaveAndReturn("135-codes") { XCTAssertTrue(codes.exists, "The codes are still there") }
    }

    /// iPad only, and last: the second window is there again at every start.
    func test76TwoWindows() {
        try? FileManager.default.removeItem(atPath: "/tmp/preview-windows.txt")
        // The second window comes to the front, locked.
        launchLocked("yes,no,no,no", environment: ["PREVIEW_WINDOWS": "2"])
        pause(12)
        shot("136-windows-1-open")
        noteWindows("open")
        XCUIDevice.shared.press(.home)
        pause(3)
        app.activate()
        pause(5)
        shot("136-windows-2-back")
        noteWindows("back")
        // Where the button stands in front, not the one of a hidden window.
        for _ in 0..<5 where !isTheFrontOpen {
            tapSpot(of: unlock)
            pause(4)
        }
        shot("136-windows-3-unlocked")
        noteWindows("unlocked")
        XCTAssertTrue(isTheFrontOpen, "The window in front is open")
        app.terminate()
    }

    /// The app writes a line for each change: window, in front or not, locked or open.
    private var isTheFrontOpen: Bool {
        let lines = ((try? String(contentsOfFile: "/tmp/preview-windows.txt", encoding: .utf8)) ?? "").split(separator: "\n")
        let last = Dictionary(lines.map { (String($0.prefix(4)), String($0)) }) { $1 }
        return last.values.contains { $0.contains(" active ") && $0.contains(" open ") }
    }

    private func noteWindows(_ name: String) {
        let states = (try? String(contentsOfFile: "/tmp/preview-windows.txt", encoding: .utf8)) ?? "none"
        let buttons = app.buttons.matching(identifier: "Unlock").allElementsBoundByIndex.map { "Unlock \($0.frame) hittable \($0.isHittable)" }
        note("windows-\(name)", ([states] + buttons).joined(separator: "\n"))
    }

    /// With the Face ID of the simulator; the workflow shows it a face.
    func test77RealFaceID() {
        launchLocked("real")
        let system = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        for name in ["OK", "Allow"] {
            let button = system.alerts.buttons[name].firstMatch
            if button.waitForExistence(timeout: 4) { button.tap(); break }
        }
        shot("137-face-0")
        XCTAssertTrue(element("signed-in-root").waitForExistence(timeout: 30))
        openSavedChat("conversation-preview-1")
        scrollToTheMiddle()
        let before = place()
        shot("137-face-1-before")
        XCUIDevice.shared.press(.home)
        pause(3)
        app.activate()
        pause(1)
        shot("137-face-2-asking")
        XCTAssertTrue(chat.waitForExistence(timeout: 30))
        pause(3)
        shot("137-face-3-back")
        XCTAssertFalse(unlock.exists, "Not locked again by the question itself")
        isAtTheSamePlace(as: before, "face")
        app.terminate()
    }

    /// "2 / 2" only stands under a finished reply.
    func test78SecondReply() {
        launch()
        if UIDevice.current.userInterfaceIdiom == .pad { element("new-chat-button").tap() }
        // The iPhone comes back to the chat of the walk before.
        let pencil = app.buttons["chat-new-chat-button"]
        if UIDevice.current.userInterfaceIdiom == .phone, pencil.waitForExistence(timeout: 5) { pencil.tap(); pause(1) }
        send(question)
        let again = app.buttons["regenerate-answer"]
        XCTAssertTrue(again.waitForExistence(timeout: 90))
        pause(1)
        again.tap()
        let confirm = app.buttons["response-regeneration-submit"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 5))
        pause(1)
        shot("138-second-1-sheet")
        confirm.tap()
        for step in 1...6 {
            pause(5)
            shot("138-second-2-arriving-\(step)")
            // Read twice: the reply can end between the two looks.
            let hasBoth = app.buttons["Previous branch"].exists
            if app.buttons["Stop response"].exists { XCTAssertFalse(hasBoth) }
        }
        XCTAssertTrue(app.buttons["Previous branch"].waitForExistence(timeout: 90), "Both replies are kept")
        pause(1)
        shot("138-second-3-done")
        chat.swipeDown(velocity: .slow)
        pause(1)
        shot("138-second-4-scrolled")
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
        XCTAssertTrue(app.buttons["Previous branch"].waitForExistence(timeout: 90), "Both replies are kept")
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

    /// The first reply ends in a long chat while a second message waits. Stood
    /// still for good in a film of build 61.
    func testRepeatQueuedInALongChat() {
        launch()
        openSavedChat("conversation-preview-1")
        pause(2)
        send(question)
        pause(8)
        openBox()
        app.typeText("What should I pack?")
        pause(0.5)
        queueDraft()
        pause(0.8)
        app.scrollViews.matching(NSPredicate(format: "identifier BEGINSWITH 'chat-view-'")).firstMatch
            .coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.4)).tap()
        pause(45)
        // Stops here with "main thread busy" when the app stands still.
        XCTAssertTrue(element("signed-in-root").exists)
        print("SWIPE fine 0")
        shot("140-long-chat-after-the-reply")
        app.terminate()
    }

    /// The box grows and shrinks while the chat stands somewhere in the middle.
    /// Stood still for good in a film of build 61.
    func testRepeatGrowingBoxInTheMiddle() {
        launch()
        openSavedChat("conversation-preview-1")
        pause(2)
        openBox()
        for spot in 1...6 {
            for _ in 0..<Int.random(in: 1...2) {
                app.coordinate(withNormalizedOffset: CGVector(dx: 0.7, dy: 0.3)).press(
                    forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.7, dy: Double.random(in: 0.35...0.5)))
                )
            }
            pause(0.5)
            openBox()
            for _ in 0..<3 {
                app.typeText("\n\n\n\n")
                pause(0.3)
                app.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 4))
                pause(0.3)
            }
            XCTAssertTrue(element("signed-in-root").exists)
            print("SWIPE fine \(spot)")
        }
        shot("141-box-in-the-middle")
        app.terminate()
    }

    /// Reading inside the last messages: leaving the app and a growing box must
    /// not push the page away.
    func testRepeatStaysInPlace() {
        launch()
        openSavedChat("conversation-preview-1")
        pause(2)
        let chat = app.scrollViews.matching(NSPredicate(format: "identifier BEGINSWITH 'chat-view-'")).firstMatch
        for spot in 1...4 {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.7, dy: 0.35)).press(
                forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.7, dy: Double.random(in: 0.5...0.75)))
            )
            pause(1.5)
            compare("home \(spot)") {
                XCUIDevice.shared.press(.home)
                pause(3)
                app.activate()
                XCTAssertTrue(chat.waitForExistence(timeout: 20))
            }
        }
        compare("keyboard") { openBox() }
        for _ in 1...4 {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.7, dy: 0.25)).press(
                forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.7, dy: Double.random(in: 0.3...0.42)))
            )
            pause(1.5)
            compare("box") {
                openBox()
                app.typeText("\n\n\n\n")
                pause(1)
                app.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 4))
            }
        }
        app.terminate()
    }

    /// The app is new on the phone, so the list guesses every height.
    func testKeyboardAtTheWorstPlace() {
        launch()
        openSavedChat("conversation-preview-1")
        pause(2)
        goToTheWorstPlace()
        compare("keyboard") { openBox() }
        compare("closed") {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.35)).tap()
            pause(1)
        }
        compare("again") { openBox() }
        compare("box") {
            app.typeText("\n\n\n\n")
            pause(1)
            app.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 4))
        }
        app.terminate()
    }

    private func goToTheWorstPlace() {
        func drag(_ way: CGFloat) {
            let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.7, dy: way > 0 ? 0.2 : 0.45))
            start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: 0, dy: way)), withVelocity: .slow, thenHoldForDuration: 0.2)
        }
        for _ in 0..<16 {
            let now = place()
            if let now, now.message == "message-preview-1-reply-78" {
                if (0...100).contains(now.top) { break }
                drag(max(-200, min(200, 50 - now.top)))
            } else if let now, now.message.hasSuffix("-79") {
                drag(200)
            } else {
                drag(-120)
            }
        }
    }

    /// The keyboard is there first, then someone reads further up, then it goes.
    func testKeyboardClosesWhileReading() {
        launch()
        openSavedChat("conversation-preview-1")
        pause(2)
        openBox()
        pause(1)
        goToTheWorstPlace()
        shot("160-reading-keyboard")
        compare("closes") {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.35)).tap()
            pause(1)
        }
        shot("160-reading-closed")
        compare("opens") { openBox() }
        shot("160-reading-again")
        // The end can be scrolled out from behind the keyboard.
        var isThere = false
        for _ in 0..<14 where !isThere {
            isThere = !app.buttons["jump-to-latest"].exists
            let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.7, dy: 0.45))
            start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: 0, dy: isThere ? -120 : -300)))
            pause(0.5)
        }
        pause(1)
        let last = app.buttons.matching(NSPredicate(format: "label == 'Copy answer'")).allElementsBoundByIndex
            .map(\.frame).max { $0.maxY < $1.maxY } ?? .zero
        let gap = draft.frame.minY - last.maxY
        print("PLACE end \((0...160).contains(gap) && app.keyboards.firstMatch.exists ? "same" : "moved") gap \(Int(gap)) keyboard \(app.keyboards.firstMatch.exists)")
        shot("160-reading-end")
        app.terminate()
    }

    func testRepeatKeyboardNearTheEnd() {
        launch()
        openSavedChat("conversation-preview-1")
        pause(2)
        for _ in 1...4 {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.7, dy: 0.35)).press(
                forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.7, dy: Double.random(in: 0.5...0.75)))
            )
            pause(1)
        }
        compare("home") {
            XCUIDevice.shared.press(.home)
            pause(2)
            app.activate()
        }
        compare("keyboard") { openBox() }
        compare("box") {
            app.typeText("\n\n\n\n")
            pause(1)
            app.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 4))
        }
        app.terminate()
    }

    private func compare(_ name: String, after doing: () -> Void) {
        let before = place()
        doing()
        pause(2)
        let after = place()
        let isSame = before?.message == after?.message && abs((before?.top ?? 0) - (after?.top ?? 999)) <= 12
        print("PLACE \(name) \(isSame ? "same" : "moved") \(before.map { "\($0.message) \(Int($0.top))" } ?? "-") \(after.map { "\($0.message) \(Int($0.top))" } ?? "-")")
    }

    /// The last messages together are shorter than the screen, so guessed ones
    /// are in sight at the end of the chat.
    func testRepeatShortMessagesAtTheEnd() {
        launch("short-end")
        openSavedChat("conversation-preview-1")
        pause(2)
        let chat = app.scrollViews.matching(NSPredicate(format: "identifier BEGINSWITH 'chat-view-'")).firstMatch
        openBox()
        for _ in 0..<3 {
            app.typeText("\n\n\n\n")
            pause(0.3)
            app.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 4))
            pause(0.3)
        }
        chat.swipeDown()
        pause(1)
        chat.swipeUp()
        pause(1)
        send(question)
        pause(Double.random(in: 6...16))
        chat.swipeDown()
        pause(2)
        chat.swipeUp()
        pause(25)
        XCTAssertTrue(element("signed-in-root").exists)
        print("SWIPE fine 0")
        shot("142-short-messages-at-the-end")
        app.terminate()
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
        // Not the one under a reply, which has the same name.
        let again = app.buttons.matching(
            NSPredicate(format: "label == 'Try again' AND identifier != 'regenerate-answer'")
        ).firstMatch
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
        print("NOTE \(name) \(text.prefix(300).replacingOccurrences(of: "\n", with: " | "))")
    }

    private func openList() {
        guard UIDevice.current.userInterfaceIdiom == .phone else { return }
        let opener = app.buttons.matching(
            NSPredicate(format: "identifier == 'open-sidebar-button' OR identifier == 'placeholder-open-sidebar'")
        ).firstMatch
        if opener.waitForExistence(timeout: 15) { opener.tap() }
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
                format: "%@ frames=%d late=%d lost_ms_per_s=%.1f worst_ms=%.0f\n",
                name, gaps.count, late.count, lost * 1_000 / end.timeIntervalSince(start), (gaps.max() ?? 0) * 1_000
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

    /// The keyboard comes at the end of a long chat, while a reply arrives, further up and on return.
    func test94KeyboardAtTheEnd() {
        if UIDevice.current.userInterfaceIdiom == .pad { XCUIDevice.shared.orientation = .landscapeLeft }
        launch()
        openSavedChat("conversation-preview-1")
        pause(3)
        let chat = app.scrollViews.matching(NSPredicate(format: "identifier BEGINSWITH 'chat-view-'")).firstMatch
        func close() {
            chat.coordinate(withNormalizedOffset: CGVector(dx: 0.98, dy: 0.2)).tap()
            pause(2.5)
        }
        for round in 1...2 {
            openBox()
            pause(2.5)
            shot("r21-1-end-open-\(round)")
            close()
        }
        shot("r21-2-end-closed")
        openBox()
        pause(2)
        app.typeText("Make me a trip budget. We are two people, and tell me what to book first and what can wait until the week before we leave.")
        pause(2)
        shot("r21-3-long-draft")
        element("composer-send").tap()
        pause(1)
        close()
        openBox()
        pause(2)
        shot("r21-4-arriving-open")
        pause(8)
        shot("r21-5-arrived-open")
        close()
        chat.swipeDown()
        chat.swipeDown()
        pause(2.5)
        shot("r21-6-reading")
        openBox()
        pause(2.5)
        shot("r21-7-reading-open")
        close()
        let arrow = app.buttons["jump-to-latest"]
        XCTAssertTrue(arrow.waitForExistence(timeout: 5), "Still reading further up")
        arrow.tap()
        pause(3)
        openBox()
        pause(2)
        XCUIDevice.shared.press(.home)
        pause(3)
        app.activate()
        pause(3)
        shot("r21-8-back-open")
        close()
        shot("r21-9-back-closed")
    }

    /// The box opens and closes while someone reads further up, and at the end. The film shows what moves first.
    func test92BoxOpens() {
        if UIDevice.current.userInterfaceIdiom == .pad { XCUIDevice.shared.orientation = .landscapeLeft }
        launch()
        openSavedChat("conversation-preview-1")
        pause(3)
        let chat = app.scrollViews.matching(NSPredicate(format: "identifier BEGINSWITH 'chat-view-'")).firstMatch
        func close() {
            chat.coordinate(withNormalizedOffset: CGVector(dx: 0.98, dy: 0.2)).tap()
            pause(2.5)
        }
        chat.swipeDown()
        chat.swipeDown()
        pause(2.5)
        shot("r20-1-reading")
        for round in 1...3 {
            openBox()
            pause(2.5)
            shot("r20-2-open-\(round)")
            close()
        }
        shot("r20-3-closed")
        let arrow = app.buttons["jump-to-latest"]
        XCTAssertTrue(arrow.waitForExistence(timeout: 5), "Still reading further up")
        arrow.tap()
        pause(3)
        shot("r20-4-end")
        openBox()
        pause(2.5)
        shot("r20-5-end-open")
        close()
        shot("r20-6-end-closed")
        // A draft that grows by lines while reading: the box and the arrow are there at once.
        chat.swipeDown()
        chat.swipeDown()
        pause(2)
        openBox()
        pause(2)
        app.typeText("Which of these should we book first, and what can wait until the week before we leave, if the prices stay as they are now and nobody else joins us?")
        pause(2)
        shot("r20-7-long-draft")
    }

    /// A notice over the message box, the opened hit in the list, and the search without a network.
    func test91Readability() {
        let isPad = UIDevice.current.userInterfaceIdiom == .pad
        let isAfter = ProcessInfo.processInfo.environment["PREVIEW_READ"] == "after"
        if isPad { XCUIDevice.shared.orientation = .landscapeLeft }
        launch("find")
        search("sleeper")
        pause(1.5)
        app.buttons["search-conversation-preview-old-1"].tap()
        XCTAssertTrue(app.buttons["jump-to-latest"].waitForExistence(timeout: 10))
        pause(1)
        shot("r19-1-notice")
        openList()
        pause(1.5)
        shot("r19-2-marked")
        let chat = app.buttons["search-conversation-preview-old-1"]
        let isChatMarked = chat.waitForExistence(timeout: 5) && chat.isSelected
        var isMessageMarked = false
        var others = 0
        app.segmentedControls.firstMatch.buttons["Messages"].tap()
        pause(1.5)
        let hits = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'search-message-'"))
        if hits.firstMatch.waitForExistence(timeout: 5) {
            let identifier = hits.firstMatch.identifier
            hits.firstMatch.tap()
            pause(2.5)
            openList()
            pause(1.5)
            shot("r19-2-marked-message")
            isMessageMarked = app.buttons[identifier].isSelected
            others = hits.allElementsBoundByIndex.filter { $0.identifier != identifier && $0.isSelected }.count
        }
        note("marked", "chat \(isChatMarked) message \(isMessageMarked) others \(others)")
        if isAfter {
            XCTAssertTrue(isChatMarked, "The opened chat is marked")
            XCTAssertTrue(isMessageMarked, "The opened message is marked")
            XCTAssertEqual(others, 0, "No other message is marked")
        }

        // A chat opened by its title must not leave a message of it marked.
        app.terminate()
        launch("find")
        search("spring")
        pause(1.5)
        app.segmentedControls.firstMatch.buttons["Messages"].tap()
        pause(1.5)
        let spring = app.buttons.matching(
            NSPredicate(format: "identifier BEGINSWITH 'search-message-' AND label CONTAINS 'Vienna in spring'")
        ).firstMatch
        XCTAssertTrue(spring.waitForExistence(timeout: 5))
        let identifier = spring.identifier
        spring.tap()
        pause(2.5)
        openList()
        pause(1.5)
        let wasMarked = app.buttons[identifier].isSelected
        app.segmentedControls.firstMatch.buttons["Chats"].tap()
        pause(1.5)
        app.buttons["search-conversation-preview-old-2"].tap()
        pause(2.5)
        openList()
        pause(1.5)
        app.segmentedControls.firstMatch.buttons["Messages"].tap()
        pause(1.5)
        shot("r19-5-after-title")
        let staysMarked = app.buttons[identifier].isSelected
        note("title", "marked \(wasMarked) stays \(staysMarked)")
        if isAfter {
            XCTAssertTrue(wasMarked)
            XCTAssertFalse(staysMarked, "Opened by its title, no message stays marked")
        }

        app.terminate()
        launch("lost")
        openSavedChat("conversation-preview-1")
        pause(2)
        search("week 41 in short")
        pause(2.5)
        shot("r19-3-offline-hits")

        app.terminate()
        launch("lost")
        search("zeppelin")
        pause(2.5)
        shot("r19-4-offline-nothing")
    }

    /// Written on the computer while the app was away.
    func test90BackFromAway() {
        if UIDevice.current.userInterfaceIdiom == .pad { XCUIDevice.shared.orientation = .landscapeLeft }
        launch(environment: ["PREVIEW_ELSEWHERE": "1"])
        openSavedChat()
        pause(2)
        shot("away-1-left")
        XCUIDevice.shared.press(.home)
        pause(3)
        app.activate()
        pause(4)
        shot("away-2-back")
        let reply = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'in the fridge'")).firstMatch
        let isThere = reply.waitForExistence(timeout: 5)
        openList()
        pause(1.5)
        shot("away-3-list")
        let isListed = app.staticTexts["Packing list for Saturday"].waitForExistence(timeout: 5)
        note("away", "reply \(isThere) listed \(isListed)")
        guard ProcessInfo.processInfo.environment["PREVIEW_AWAY"] == "after" else { return }
        XCTAssertTrue(isThere, "The reply written elsewhere is in the open chat")
        XCTAssertTrue(isListed, "The chat written elsewhere is listed")
    }

    private func openSavedChat(_ identifier: String = "conversation-preview-0") {
        let row = element(identifier)
        if !row.waitForExistence(timeout: 3) {
            let opener = app.buttons.matching(NSPredicate(format: "identifier == 'open-sidebar-button' OR identifier == 'placeholder-open-sidebar'")).firstMatch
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
