import XCTest

@MainActor
final class ConversationNavigationUITests: XCTestCase {
    private func element(_ identifier: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }

    private func waitUntilEnabledAndHittable(
        _ element: XCUIElement,
        timeout: TimeInterval
    ) -> Bool {
        let predicate = NSPredicate { candidate, _ in
            guard let candidate = candidate as? XCUIElement else { return false }
            return candidate.exists && candidate.isEnabled && candidate.isHittable
        }
        let expectation = XCTNSPredicateExpectation(predicate: predicate, object: element)
        return XCTWaiter.wait(for: [expectation], timeout: timeout) == .completed
    }

    private func launchFixtureApp() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-ui-test-fixtures"]
        app.launch()
        XCTAssertTrue(
            app.otherElements["signed-in-root"].waitForExistence(timeout: 5),
            "The deterministic signed-in fixture root should be visible."
        )
        // Fixture mode skips the landing canvas and shows the placeholder.
        let sidebarOpener = app.buttons["placeholder-open-sidebar"]
        XCTAssertTrue(waitUntilEnabledAndHittable(sidebarOpener, timeout: 5))
        sidebarOpener.tap()
        let row = app.buttons["conversation-fixture-conversation"]
        XCTAssertTrue(
            row.waitForExistence(timeout: 5),
            "Chats should show the conversation list."
        )
        XCTAssertTrue(
            waitUntilEnabledAndHittable(row, timeout: 5),
            "Chat rows must be tappable."
        )
        return app
    }

    func testClosingChatsPreservesTheCurrentConversation() throws {
        continueAfterFailure = false
        let app = launchFixtureApp()
        app.buttons["conversation-fixture-conversation"].tap()
        let opener = app.buttons["open-sidebar-button"]
        XCTAssertTrue(opener.waitForExistence(timeout: 5))
        opener.tap()
        let done = app.buttons["close-chats"]
        XCTAssertTrue(done.waitForExistence(timeout: 5))
        done.tap()
        XCTAssertTrue(done.waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Fixture message 080"].waitForExistence(timeout: 5))
    }

    func testTargetDropdownStartsANewChatFromTheProviderPages() throws {
        continueAfterFailure = false
        let app = launchFixtureApp()
        app.buttons["conversation-fixture-conversation"].tap()
        XCTAssertTrue(app.scrollViews["chat-view-fixture-conversation"].waitForExistence(timeout: 3))

        let changeTarget = openedModelButton(in: app)
        XCTAssertTrue(changeTarget.waitForExistence(timeout: 3))
        changeTarget.tap()
        XCTAssertTrue(element("target-dropdown", in: app).waitForExistence(timeout: 12))
        let provider = app.buttons["target-provider-endpoint:openAI"]
        XCTAssertTrue(provider.waitForExistence(timeout: 5))
        provider.tap()
        let fixtureTarget = app.buttons["target-option-endpoint:openAI:fixture-model"]
        XCTAssertTrue(fixtureTarget.waitForExistence(timeout: 3))
        fixtureTarget.tap()

        let switchedEnvelope = openedModelButton(in: app)
        XCTAssertTrue(switchedEnvelope.waitForExistence(timeout: 3))
        XCTAssertTrue(
            (switchedEnvelope.value as? String)?.contains("fixture-model") == true,
            "The new canvas must report the chosen target."
        )
    }

    func testTemporaryToggleReplacesTheUnsentCanvasInPlace() throws {
        continueAfterFailure = false
        let app = launchFixtureApp()
        app.buttons["conversation-fixture-conversation"].tap()
        XCTAssertTrue(app.scrollViews["chat-view-fixture-conversation"].waitForExistence(timeout: 3))
        // Pre-send controls (presets, temporary toggle) live on an empty
        // canvas only; spin one up from the pencil.
        let pencil = app.buttons["chat-new-chat-button"]
        XCTAssertTrue(pencil.waitForExistence(timeout: 5))
        pencil.tap()
        let temporaryToggle = app.buttons["temporary-chat-button"]
        XCTAssertTrue(
            temporaryToggle.waitForExistence(timeout: 5),
            "The authenticated fixture role and interface policy should expose Temporary Chat."
        )
        temporaryToggle.tap()
        XCTAssertTrue(app.staticTexts["Temporary chat"].waitForExistence(timeout: 5))
    }

    func testPresetDropdownAppliesAPresetToANewUnsentChat() throws {
        continueAfterFailure = false
        let app = launchFixtureApp()
        app.buttons["conversation-fixture-conversation"].tap()
        XCTAssertTrue(app.scrollViews["chat-view-fixture-conversation"].waitForExistence(timeout: 3))
        // Pre-send controls (presets, temporary toggle) live on an empty
        // canvas only; spin one up from the pencil.
        let pencil = app.buttons["chat-new-chat-button"]
        XCTAssertTrue(pencil.waitForExistence(timeout: 5))
        pencil.tap()
        XCTAssertTrue(app.buttons["chat-options"].waitForExistence(timeout: 5))
        app.buttons["chat-options"].tap()

        let presetButton = app.buttons["preset-picker-button"]
        XCTAssertTrue(presetButton.waitForExistence(timeout: 5))
        presetButton.tap()
        XCTAssertTrue(element("preset-picker", in: app).waitForExistence(timeout: 5))
        let research = app.buttons["preset-option-preset-fixture"]
        XCTAssertTrue(research.waitForExistence(timeout: 5))
        research.tap()

        let envelope = openedModelButton(in: app)
        XCTAssertTrue(envelope.waitForExistence(timeout: 3))
        XCTAssertTrue(
            (envelope.value as? String)?.contains("fixture-model-2") == true,
            "Applying a preset should start an editable local chat with its reviewed target."
        )
    }

    func testReviewedTargetCanBeSavedAsANativePreset() throws {
        continueAfterFailure = false
        let app = launchFixtureApp()
        app.buttons["conversation-fixture-conversation"].tap()
        XCTAssertTrue(app.scrollViews["chat-view-fixture-conversation"].waitForExistence(timeout: 3))
        // Pre-send controls (presets, temporary toggle) live on an empty
        // canvas only; spin one up from the pencil.
        let pencil = app.buttons["chat-new-chat-button"]
        XCTAssertTrue(pencil.waitForExistence(timeout: 5))
        pencil.tap()
        XCTAssertTrue(app.buttons["chat-options"].waitForExistence(timeout: 5))
        app.buttons["chat-options"].tap()

        let presetButton = app.buttons["preset-picker-button"]
        XCTAssertTrue(presetButton.waitForExistence(timeout: 5))
        presetButton.tap()
        XCTAssertTrue(element("preset-picker", in: app).waitForExistence(timeout: 5))
        let saveSetup = app.buttons["preset-save-current"]
        XCTAssertTrue(saveSetup.waitForExistence(timeout: 3))
        saveSetup.tap()
        XCTAssertTrue(element("preset-create-sheet", in: app).waitForExistence(timeout: 3))

        let name = app.textFields["preset-create-title"]
        XCTAssertTrue(name.waitForExistence(timeout: 3))
        name.tap()
        name.typeText("Native fixture preset")
        let instructions = element("preset-create-instructions", in: app)
        XCTAssertTrue(instructions.exists)
        instructions.tap()
        instructions.typeText("Answer with verified sources.")

        let save = app.buttons["preset-create-save"]
        XCTAssertTrue(waitUntilEnabledAndHittable(save, timeout: 3))
        save.tap()

        XCTAssertTrue(element("preset-create-sheet", in: app).waitForNonExistence(timeout: 5))
        // The confirmed preset appears in the preset dropdown for the next new chat.
        app.buttons["chat-options"].tap()
        let presetButtonAgain = app.buttons["preset-picker-button"]
        XCTAssertTrue(presetButtonAgain.waitForExistence(timeout: 5))
        presetButtonAgain.tap()
        XCTAssertTrue(element("preset-picker", in: app).waitForExistence(timeout: 5))
        XCTAssertTrue(
            app.buttons["Native fixture preset"].waitForExistence(timeout: 8),
            "The saved preset should appear in the preset dropdown after refresh."
        )
    }

    func testPrivateBasicAgentCanBeCreatedFromReviewedModel() throws {
        continueAfterFailure = false
        let app = launchFixtureApp()

        app.buttons["account-menu-button"].tap()
        let agents = app.buttons["Agents"]
        XCTAssertTrue(agents.waitForExistence(timeout: 3))
        agents.tap()

        XCTAssertTrue(element("agents-library", in: app).waitForExistence(timeout: 5))
        let newAgent = app.buttons["agent-create"]
        XCTAssertTrue(waitUntilEnabledAndHittable(newAgent, timeout: 5))
        newAgent.tap()
        XCTAssertTrue(element("agent-create-sheet", in: app).waitForExistence(timeout: 5))

        let name = app.textFields["agent-create-name"]
        XCTAssertTrue(name.waitForExistence(timeout: 3))
        name.tap()
        name.typeText("Native researcher")

        let description = app.textFields["agent-create-description"]
        description.tap()
        description.typeText("Fixture evidence assistant")

        let category = app.buttons["category-selector"]
        category.tap()
        app.buttons["research"].tap()
        XCTAssertEqual(category.value as? String, "research")

        app.buttons["agent-create-model"].tap()
        let provider = app.buttons["target-provider-endpoint:openAI"]
        XCTAssertTrue(waitUntilEnabledAndHittable(provider, timeout: 5))
        provider.tap()
        let model = app.buttons["target-option-openAI:fixture-model"]
        XCTAssertTrue(waitUntilEnabledAndHittable(model, timeout: 5))
        model.tap()

        let instructions = element("agent-create-instructions", in: app)
        XCTAssertTrue(instructions.exists)
        instructions.tap()
        instructions.typeText("Use primary sources and explain uncertainty.")

        let create = app.buttons["agent-create-confirm"]
        XCTAssertTrue(waitUntilEnabledAndHittable(create, timeout: 3))
        create.tap()

        XCTAssertTrue(element("agent-create-sheet", in: app).waitForNonExistence(timeout: 5))
        XCTAssertTrue(
            app.buttons["Native researcher"].waitForExistence(timeout: 5),
            "The directory should refresh only after the strict 201 confirmation."
        )
    }

    func testAccountFileLibraryLoadsSearchesAndOpensSafeDetails() throws {
        continueAfterFailure = false
        let app = launchFixtureApp()

        app.buttons["account-menu-button"].tap()
        let files = app.buttons["Files"]
        XCTAssertTrue(files.waitForExistence(timeout: 3))
        files.tap()

        XCTAssertTrue(element("file-library", in: app).waitForExistence(timeout: 5))
        let search = app.searchFields["Search files"]
        XCTAssertTrue(search.waitForExistence(timeout: 3))
        search.tap()
        search.typeText("budget")

        let budget = element("file-library-item-0", in: app)
        XCTAssertTrue(budget.waitForExistence(timeout: 3))
        XCTAssertFalse(element("file-library-item-1", in: app).exists)
        budget.tap()

        XCTAssertTrue(element("file-library-detail", in: app).waitForExistence(timeout: 3))
        XCTAssertTrue(app.staticTexts["Budget.pdf"].exists)
        XCTAssertTrue(
            app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'PDF'")).firstMatch.exists
        )
        XCTAssertFalse(app.staticTexts["s3"].exists)
        XCTAssertTrue(element("file-preview-text", in: app).waitForExistence(timeout: 3))
        XCTAssertTrue(app.staticTexts["Budget preview fixture"].exists)

        let download = app.buttons["file-download-action"]
        XCTAssertTrue(download.waitForExistence(timeout: 3))
        download.tap()
        XCTAssertTrue(
            app.buttons["file-download-share"].waitForExistence(timeout: 5),
            "A successful protected transfer should expose only the native Share/Save handoff."
        )

        let delete = app.buttons["file-delete-action"]
        for _ in 0..<4 where !delete.isHittable {
            app.swipeUp()
        }
        XCTAssertTrue(
            waitUntilEnabledAndHittable(delete, timeout: 3),
            "A server-compatible owner file should expose the confirmed deletion action."
        )
        delete.tap()
        let confirm = app.buttons["Move to Trash"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 3))
        confirm.tap()

        XCTAssertTrue(
            app.staticTexts["No matching files"].waitForExistence(timeout: 5),
            "The detail should dismiss only after a fresh owner catalog proves the file absent."
        )
        XCTAssertFalse(element("file-library-item-0", in: app).exists)
    }

    func testExistingConversationOpensItsMatchingChatAndMessage() throws {
        continueAfterFailure = false
        let app = launchFixtureApp()
        let conversation = app.buttons["conversation-fixture-conversation"]
        XCTAssertEqual(
            app.buttons.matching(identifier: "conversation-fixture-conversation").count,
            1,
            "The chat row must remain the row's single semantic identity."
        )
        conversation.tap()

        XCTAssertTrue(app.scrollViews["chat-view-fixture-conversation"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.otherElements["message-fixture-message-80"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.staticTexts["Fixture message 080"].exists)

        let envelope = openedModelButton(in: app)
        XCTAssertTrue(envelope.exists)
        XCTAssertEqual(envelope.label, "Message setup")
        XCTAssertEqual(
            envelope.value as? String,
            "Target: fixture-model. Attachments: No attachments. Server: ui-test.invalid."
        )
        let attachmentMenu = app.buttons["attachment-menu"]
        XCTAssertTrue(attachmentMenu.exists)
        // Holding shows the recent photos, and a tap still opens the menu.
        attachmentMenu.press(forDuration: 1)
        let allPhotos = app.buttons["all-photos"]
        XCTAssertTrue(allPhotos.waitForExistence(timeout: 8))
        XCTAssertFalse(app.buttons["attach-photo"].exists)
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.2)).tap()
        XCTAssertTrue(allPhotos.waitForNonExistence(timeout: 5))
        attachmentMenu.tap()
        XCTAssertTrue(app.buttons["attach-photo"].waitForExistence(timeout: 2))
        XCTAssertTrue(app.buttons["attach-camera"].exists)
        XCTAssertTrue(app.buttons["attach-file"].exists)
    }

    func testManualHistoryScrollRevealsJumpToLatestAndReturnsToLatestMessage() throws {
        continueAfterFailure = false
        let app = launchFixtureApp()
        app.buttons["conversation-fixture-conversation"].tap()
        let history = app.scrollViews["chat-view-fixture-conversation"]
        XCTAssertTrue(history.waitForExistence(timeout: 3))
        XCTAssertTrue(app.otherElements["message-fixture-message-80"].waitForExistence(timeout: 3))

        history.swipeDown()
        history.swipeDown()
        let jumpToLatest = app.buttons["jump-to-latest"]
        XCTAssertTrue(jumpToLatest.waitForExistence(timeout: 3))
        jumpToLatest.tap()

        XCTAssertTrue(element("message-fixture-message-80", in: app).waitForExistence(timeout: 3))
        XCTAssertTrue(app.staticTexts["Fixture message 080"].exists)
    }

    func testArtifactCardPushesNativeWorkspaceAndBackPreservesChat() throws {
        continueAfterFailure = false
        let app = launchFixtureApp()
        app.buttons["conversation-fixture-conversation"].tap()

        XCTAssertTrue(app.scrollViews["chat-view-fixture-conversation"].waitForExistence(timeout: 3))
        let artifact = app.buttons["message-artifact-0"]
        XCTAssertTrue(artifact.waitForExistence(timeout: 5))
        artifact.tap()

        XCTAssertTrue(element("artifact-workspace", in: app).waitForExistence(timeout: 3))
        XCTAssertTrue(app.navigationBars["Fixture artifact"].exists)
        XCTAssertTrue(element("artifact-workspace-provenance", in: app).waitForExistence(timeout: 5))
        // The heading and the text are read one after the other.
        XCTAssertTrue(app.staticTexts["Native artifact workspace"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.staticTexts.matching(
            NSPredicate(format: "label ENDSWITH %@", "This stays native and readable.")
        ).firstMatch.exists)

        // One swipe from the edge goes back to the chat, the next opens the list.
        func swipeFromEdge() {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.003, dy: 0.5)).press(
                forDuration: 0.05,
                thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.5))
            )
        }
        swipeFromEdge()
        XCTAssertTrue(app.scrollViews["chat-view-fixture-conversation"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.otherElements["message-fixture-message-80"].exists)
        XCTAssertTrue(element("artifact-workspace", in: app).waitForNonExistence(timeout: 3))
        XCTAssertFalse(app.buttons["conversation-fixture-conversation"].exists)
        swipeFromEdge()
        XCTAssertTrue(app.buttons["conversation-fixture-conversation"].waitForExistence(timeout: 3))
    }

    func testExistingChatTargetSelectionStartsANewConversationWithoutRetargetingHistory() throws {
        continueAfterFailure = false
        let app = launchFixtureApp()
        app.buttons["conversation-fixture-conversation"].tap()
        XCTAssertTrue(app.scrollViews["chat-view-fixture-conversation"].waitForExistence(timeout: 3))

        let changeTarget = openedModelButton(in: app)
        XCTAssertTrue(changeTarget.waitForExistence(timeout: 3))
        XCTAssertTrue(
            waitUntilEnabledAndHittable(changeTarget, timeout: 5),
            "Changing targets must wait for authoritative routing and history readiness."
        )
        changeTarget.tap()
        XCTAssertTrue(element("target-dropdown", in: app).waitForExistence(timeout: 12))
        let provider = app.buttons["target-provider-endpoint:openAI"]
        XCTAssertTrue(provider.waitForExistence(timeout: 5))
        provider.tap()

        let target = app.buttons["target-option-endpoint:openAI:fixture-model-2"]
        XCTAssertTrue(target.waitForExistence(timeout: 3))
        // Tapping the target starts the new chat directly, LibreChat-style.
        target.tap()

        let switchedEnvelope = openedModelButton(in: app)
        XCTAssertTrue(switchedEnvelope.waitForExistence(timeout: 3))
        XCTAssertTrue(
            (switchedEnvelope.value as? String)?.contains("fixture-model-2") == true,
            "The new canvas must report the switched target."
        )

        // The drawer-era canvas replaces the main page in place; return to
        // the original conversation through the sidebar.
        let reopen = app.buttons["open-sidebar-button"]
        XCTAssertTrue(reopen.waitForExistence(timeout: 3))
        reopen.tap()
        let originalRow = app.buttons["conversation-fixture-conversation"]
        XCTAssertTrue(originalRow.waitForExistence(timeout: 5))
        originalRow.tap()
        XCTAssertTrue(app.scrollViews["chat-view-fixture-conversation"].waitForExistence(timeout: 3))
        let originalEnvelope = openedModelButton(in: app)
        XCTAssertTrue(originalEnvelope.waitForExistence(timeout: 3))
        XCTAssertTrue(
            (originalEnvelope.value as? String)?.contains("fixture-model.") == true
                || (originalEnvelope.value as? String)?.contains("fixture-model ") == true,
            "The original conversation keeps its original target."
        )
    }

    func testMessageSearchOpensAndFocusesExactNondefaultBranch() throws {
        continueAfterFailure = false
        let app = launchFixtureApp()
        let search = app.searchFields.firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 3))
        XCTAssertTrue(waitUntilEnabledAndHittable(search, timeout: 5))
        search.tap()
        search.typeText("branch match")

        let messages = app.buttons["Messages"]
        XCTAssertTrue(messages.waitForExistence(timeout: 3))
        messages.tap()

        let result = app.buttons["search-message-fixture-search-match"]
        XCTAssertTrue(result.waitForExistence(timeout: 5))
        result.tap()

        XCTAssertTrue(
            app.scrollViews["chat-view-fixture-conversation"].waitForExistence(timeout: 3)
        )
        let matchedMessage = app.otherElements["message-fixture-search-match"]
        XCTAssertTrue(matchedMessage.waitForExistence(timeout: 8))
        XCTAssertTrue(matchedMessage.isHittable)
        XCTAssertFalse(
            app.otherElements["message-fixture-message-80"].exists,
            "The default branch tail must not remain projected after exact-hit focus"
        )
    }

    /// On a phone the model button appears once the message box is open.
    private func openedModelButton(in app: XCUIApplication) -> XCUIElement {
        let button = app.buttons["execution-envelope"]
        let draft = element("composer-draft", in: app)
        if !button.waitForExistence(timeout: 2), draft.waitForExistence(timeout: 5) { draft.tap() }
        return button
    }

    private func openLastResponseMenu(in app: XCUIApplication) {
        let response = app.otherElements["message-fixture-message-80"]
        let actions = response.buttons["reply-actions"]
        XCTAssertTrue(waitUntilEnabledAndHittable(actions, timeout: 5))
        actions.tap()
    }

    func testSelectedAssistantOffersOneShotResponseRegenerationReview() throws {
        continueAfterFailure = false
        let app = launchFixtureApp()
        app.buttons["conversation-fixture-conversation"].tap()

        let regenerate = app.otherElements["message-fixture-message-80"].buttons["regenerate-answer"]
        XCTAssertTrue(waitUntilEnabledAndHittable(regenerate, timeout: 6))
        regenerate.tap()

        XCTAssertTrue(element("response-regeneration-sheet", in: app).waitForExistence(timeout: 3))
        XCTAssertTrue(app.staticTexts["The reply you have now and everything after it stay."].exists)
        XCTAssertTrue(app.staticTexts["The new reply comes from the model of this chat: fixture-model."].exists)
        XCTAssertTrue(app.buttons["response-regeneration-submit"].isEnabled)
        app.buttons["Cancel"].tap()
        XCTAssertTrue(element("response-regeneration-sheet", in: app).waitForNonExistence(timeout: 3))
    }

    func testSavedMessageOffersOneShotConversationForkReview() throws {
        continueAfterFailure = false
        let app = launchFixtureApp()
        app.buttons["conversation-fixture-conversation"].tap()

        openLastResponseMenu(in: app)

        let fork = app.buttons["Branch in new chat"]
        XCTAssertTrue(fork.waitForExistence(timeout: 6))
        fork.tap()

        XCTAssertTrue(element("conversation-fork-sheet", in: app).waitForExistence(timeout: 3))
        XCTAssertTrue(app.staticTexts["Original conversation stays unchanged"].exists)
        XCTAssertTrue(app.staticTexts["Copies the selected path through this message"].exists)
        XCTAssertTrue(app.buttons["submit-conversation-fork"].isEnabled)
        app.buttons["Cancel"].tap()
        XCTAssertTrue(element("conversation-fork-sheet", in: app).waitForNonExistence(timeout: 3))
    }

    func testVoiceOverLabelsSelectionOrderAndTouchTargets() throws {
        continueAfterFailure = false
        let app = launchFixtureApp()
        let conversation = app.buttons["conversation-fixture-conversation"]
        XCTAssertTrue(conversation.waitForExistence(timeout: 5))
        conversation.tap()

        XCTAssertTrue(app.scrollViews["chat-view-fixture-conversation"].waitForExistence(timeout: 5))
        let userMessage = app.otherElements["message-fixture-message-79"]
        let assistantMessage = app.otherElements["message-fixture-message-80"]
        XCTAssertTrue(userMessage.waitForExistence(timeout: 5))
        XCTAssertTrue(assistantMessage.waitForExistence(timeout: 5))
        XCTAssertEqual(userMessage.label, "You")
        XCTAssertEqual(assistantMessage.label, "Assistant")

        let replyActions = assistantMessage.buttons["reply-actions"]
        XCTAssertTrue(replyActions.waitForExistence(timeout: 5))
        let draft = element("composer-draft", in: app)
        XCTAssertTrue(draft.waitForExistence(timeout: 5))
        XCTAssertEqual(draft.label, "Message")

        // Reading order flows top-to-bottom: user turn -> reply -> actions -> composer.
        XCTAssertLessThan(userMessage.frame.minY, assistantMessage.frame.minY)
        XCTAssertLessThan(assistantMessage.frame.minY, replyActions.frame.minY)
        XCTAssertLessThan(replyActions.frame.minY, draft.frame.minY)

        // Touch targets for composer actions meet the 44pt minimum.
        let attachmentMenu = app.buttons["attachment-menu"]
        XCTAssertTrue(attachmentMenu.waitForExistence(timeout: 5))
        XCTAssertEqual(attachmentMenu.label, "Message actions")
        XCTAssertGreaterThanOrEqual(attachmentMenu.frame.width, 43.5)
        XCTAssertGreaterThanOrEqual(attachmentMenu.frame.height, 43.5)

        let sendButton = app.buttons["composer-send"]
        XCTAssertTrue(sendButton.waitForExistence(timeout: 5))
        XCTAssertGreaterThanOrEqual(sendButton.frame.width, 43.5)
        XCTAssertGreaterThanOrEqual(sendButton.frame.height, 43.5)

        // Reopening the chat list marks the active conversation as selected.
        let opener = app.buttons["open-sidebar-button"]
        XCTAssertTrue(opener.waitForExistence(timeout: 5))
        opener.tap()
        let selectedRow = app.buttons["conversation-fixture-conversation"]
        XCTAssertTrue(selectedRow.waitForExistence(timeout: 5))
        XCTAssertTrue(selectedRow.isSelected, "The active chat row must report the selected trait to VoiceOver.")
    }
}

@MainActor
final class AuditUITests: XCTestCase {
    private let app = XCUIApplication()

    private func shot(_ name: String) {
        Thread.sleep(forTimeInterval: 0.8)
        let image = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        image.name = "audit-\(name)"
        image.lifetime = .keepAlways
        add(image)
    }

    private func tap(_ id: String) throws {
        let control = app.descendants(matching: .any).matching(identifier: id).firstMatch
        guard control.waitForExistence(timeout: 8), control.isEnabled else {
            shot("missing-\(name.filter { $0.isLetter }.lowercased())")
            throw NSError(domain: id, code: 1)
        }
        control.tap()
    }

    private func openChats() throws {
        app.launchArguments.append("-ui-test-fixtures")
        app.launch()
        try tap("placeholder-open-sidebar")
        XCTAssertTrue(app.buttons["conversation-fixture-conversation"].waitForExistence(timeout: 8))
        Thread.sleep(forTimeInterval: 0.6)
    }

    private func chat() throws {
        try openChats()
        try tap("conversation-fixture-conversation")
        XCTAssertTrue(app.buttons["attachment-menu"].waitForExistence(timeout: 8))
    }

    private func openModels() throws {
        if !app.buttons["execution-envelope"].exists { try tap("composer-draft") }
        try tap("execution-envelope")
    }

    func test01Setup() throws {
        app.launchEnvironment["E2E_SERVER"] = "http://localhost:3080"
        app.launch()
        if app.buttons["connect-server"].waitForExistence(timeout: 6) {
            shot("setup")
            try tap("connect-server")
        }
        XCTAssertTrue(app.buttons["server-switch-button"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.keyboards.firstMatch.exists)
        shot("login")
        app.textFields.firstMatch.tap()
        shot("login-keyboard")
        try tap("server-switch-button")
        shot("servers")
    }

    func testChats() throws {
        try openChats()
        shot("list")
        app.buttons["conversation-fixture-conversation"].press(forDuration: 1.2)
        shot("row-menu")
    }

    func testSettings() throws {
        try openChats()
        try tap("account-menu-button")
        shot("settings")
        try tap("Agents")
        shot("agents")
        try tap("agent-create")
        shot("agent-sheet")
        try tap("agent-create-model")
        shot("agent-model")
    }

    func testComposer() throws {
        try chat()
        shot("chat")
        try tap("open-sidebar-button")
        try tap("close-chats")
        XCTAssertTrue(app.buttons["close-chats"].waitForNonExistence(timeout: 5))
        let history = app.scrollViews["chat-view-fixture-conversation"]
        XCTAssertTrue(history.waitForExistence(timeout: 5))
        history.swipeDown()
        history.swipeDown()
        XCTAssertTrue(app.buttons["jump-to-latest"].waitForExistence(timeout: 5))
        shot("history")
        try tap("jump-to-latest")
        XCTAssertTrue(app.staticTexts["Fixture message 080"].waitForExistence(timeout: 5))
        try tap("composer-draft")
        shot("keyboard")
        app.typeText("Could you explain this?\nHere is a second line.")
        shot("draft")
        try tap("attachment-menu")
        shot("attachments-keyboard")
    }

    func testAttachments() throws {
        try chat()
        try tap("attachment-menu")
        shot("attachments")
        try tap("attach-existing-file")
        shot("files")
    }

    func testModels() throws {
        try chat()
        try openModels()
        shot("providers")
        try tap("target-provider-endpoint:openAI")
        shot("models")
    }

    func testCanvas() throws {
        try chat()
        try tap("chat-new-chat-button")
        XCTAssertTrue(app.buttons["chat-options"].waitForExistence(timeout: 8))
        shot("landing")
        try tap("chat-options")
        shot("landing-options")
        try tap("preset-picker-button")
        shot("presets")
        try tap("preset-save-current")
        shot("save-preset")
    }

    func testConversation() throws {
        try chat()
        try tap("conversation-actions")
        shot("actions")
    }

    func testMessage() throws {
        try chat()
        let actions = app.otherElements["message-fixture-message-80"].buttons["reply-actions"]
        XCTAssertTrue(actions.waitForExistence(timeout: 8))
        actions.tap()
        shot("message")
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3)).tap()
        app.otherElements["message-fixture-message-80"].buttons["regenerate-answer"].tap()
        shot("regenerate")
    }

    func testLandingKeyboard() throws {
        try chat()
        try tap("chat-new-chat-button")
        XCTAssertTrue(app.buttons["chat-options"].waitForExistence(timeout: 8))
        try tap("composer-draft")
        shot("landing-keyboard")
        app.typeText("One\nTwo\nThree\nFour\nFive\nSix\nSeven\nEight")
        shot("landing-long")
        XCTAssertTrue(app.buttons["composer-send"].isHittable)
        try tap("chat-options")
        try tap("preset-picker-button")
        shot("presets-short")
    }

    func testLandingAccessibility() throws {
        app.launchArguments = ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        app.launchEnvironment["FIXTURE_LONG_NAME"] = "1"
        try chat()
        try tap("chat-new-chat-button")
        XCTAssertTrue(app.buttons["chat-options"].waitForExistence(timeout: 8))
        shot("landing-accessibility")
        try tap("temporary-chat-button")
        XCTAssertTrue(app.staticTexts["Temporary chat"].waitForExistence(timeout: 5))
        shot("landing-temporary")
        try tap("composer-draft")
        app.typeText("One\nTwo\nThree\nFour\nFive\nSix\nSeven\nEight")
        shot("landing-temporary-long")
        let privacy = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "No history")).firstMatch
        XCTAssertTrue(privacy.exists)
        let draft = app.descendants(matching: .any).matching(identifier: "composer-draft").firstMatch
        XCTAssertLessThan(privacy.frame.maxY, draft.frame.minY)
        XCTAssertTrue(app.buttons["composer-send"].isHittable)
    }

    func testOfflineLanding() throws {
        app.launchArguments = ["-ui-test-fixtures", "-offline-fixture"]
        app.launch()
        XCTAssertTrue(app.staticTexts["Reconnect to LibreChat to start a new chat."].waitForExistence(timeout: 8))
        shot("landing-offline")
        XCTAssertTrue(app.buttons["placeholder-open-sidebar"].isHittable)
    }

    func testMenuSwitch() throws {
        try chat()
        try tap("attachment-menu")
        let files = app.buttons["attach-file"]
        XCTAssertTrue(files.waitForExistence(timeout: 5))
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.2)).tap()
        XCTAssertTrue(files.waitForNonExistence(timeout: 5))
        try openModels()
        shot("menu-switch")
    }
}

/// Opt-in screenshots. A fresh fixture process prevents state leaking from
/// one form to another, including Dynamic Type and transient failures.
@MainActor
final class ParityAuditUITests: XCTestCase {
    func testLarge() { capture("large", category: "UICTContentSizeCategoryL") }
    func testAccessibilityLarge() { capture("ax", category: "UICTContentSizeCategoryAccessibilityL") }

    private func capture(_ size: String, category: String) {
        let app = XCUIApplication()
        app.launchArguments = ["-ui-test-fixtures", "-UIPreferredContentSizeCategoryName", category]
        let remote = ["catalog", "grant-agents", "versions", "grants", "parameters", "presets", "create", "sharepoint", "shared",
                      "organization", "onedrive", "tools", "handoffs", "subagents", "graphs", "speech", "langfuse"]
        for state in ["ready", "loading", "empty", "error"] {
            var screens = remote
            if state != "empty" { screens += ["version", "dictation", "queue", "revision"] }
            if state == "ready" || state == "empty" { screens.append("graph") }
            if state == "ready" || state == "loading" { screens.append("answers") }
            if state == "ready" { screens += ["branch", "add-version"] }
            for screen in screens {
                app.launchEnvironment["AUDIT_SCREEN"] = screen
                app.launchEnvironment["AUDIT_STATE"] = state
                app.launch()
                let name = "\(size)-\(screen)-\(state)"
                XCTAssertTrue(app.navigationBars.firstMatch.waitForExistence(timeout: 12), name)
                if screen == "presets", state == "ready" {
                    XCTAssertTrue(app.buttons["preset-option-preset-fixture"].waitForExistence(timeout: 8), name)
                }
                shot(name)
                if screen == "queue", state == "ready" {
                    let button = app.buttons["queued-message-turn"]
                    if button.waitForExistence(timeout: 5) {
                        button.tap()
                        XCTAssertTrue(app.navigationBars["Message"].waitForExistence(timeout: 5))
                        XCTAssertTrue(app.staticTexts["Review the quarterly delivery report"].exists)
                        shot(name + "-detail")
                    } else {
                        XCTFail("Missing queued message")
                    }
                }
                let longForm = ["answers", "parameters", "tools", "langfuse", "graph", "grants", "versions",
                                "version", "subagents", "branch", "speech", "create"]
                if (state == "ready" && longForm.contains(screen)) || screen == "sharepoint"
                    || (state == "error" && ["create", "version"].contains(screen)) {
                    app.swipeUp()
                    shot(name + "-end")
                }
                app.terminate()
            }
        }
    }

    private func shot(_ name: String) {
        Thread.sleep(forTimeInterval: 0.8)
        let image = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        image.name = "audit-\(name)"
        image.lifetime = .keepAlways
        add(image)
    }
}

@MainActor
final class ScheduleAuditUITests: XCTestCase {
    func testChannelSettings() {
        for screen in ["discord", "slack", "discord-agent", "slack-agent"] {
            for large in [false, true] {
                let app = launch("ready", large: large, screen: screen)
                let button = screen == "discord-agent" ? "Check channel" : screen == "slack-agent" ? "Connect" : "Link account"
                XCTAssertTrue(app.buttons[button].waitForExistence(timeout: 12))
                capture(screen + (large ? "-large" : ""))
                if screen == "discord-agent" { XCTAssertFalse(app.buttons[button].isEnabled) }
                if !screen.hasSuffix("-agent") {
                    app.buttons[button].tap()
                    XCTAssertTrue(app.navigationBars["Link " + screen.capitalized].waitForExistence(timeout: 5))
                    capture(screen + (large ? "-link-large" : "-link"))
                }
                app.terminate()
            }
        }
    }

    func testChannelAdmin() {
        for screen in ["discord", "slack"] {
            let app = launch("ready", screen: screen)
            let add = app.buttons["Add app"]
            XCTAssertTrue(add.waitForExistence(timeout: 12))
            add.tap()
            let save = app.buttons["save-channel-app"]
            let opened = save.waitForExistence(timeout: 12)
            capture(screen + "-admin")
            XCTAssertTrue(opened)
            if opened {
                XCTAssertFalse(save.isEnabled)
                app.buttons["Close"].tap()
                XCTAssertTrue(add.waitForExistence(timeout: 10))
            }
            app.terminate()
        }
    }

    func testEventSharing() {
        let app = launch("ready", large: true, screen: "event-setup")
        let share = app.buttons["Share Build notifications"].firstMatch
        XCTAssertTrue(share.waitForExistence(timeout: 12))
        share.tap()
        XCTAssertTrue(app.switches["Share with everyone"].firstMatch.waitForExistence(timeout: 8))
        XCTAssertFalse(app.buttons["Save"].isEnabled)
        capture("event-sharing")
    }

    func testSubscriptionAccess() {
        let app = launch("ready", large: true, screen: "events")
        XCTAssertTrue(app.buttons["Subscriptions"].waitForExistence(timeout: 12))
        app.buttons["Subscriptions"].tap()
        let access = app.buttons["Background access"].firstMatch
        XCTAssertTrue(access.waitForExistence(timeout: 8))
        access.tap()
        XCTAssertTrue(app.buttons["Revoke access"].waitForExistence(timeout: 8))
        let calendar = app.switches["Read calendar"].firstMatch
        if !calendar.exists || !calendar.isHittable { app.swipeUp() }
        XCTAssertTrue(calendar.waitForExistence(timeout: 5))
        capture("event-access")
    }

    func testSubscriptions() {
        let app = launch("ready", screen: "events")
        XCTAssertTrue(app.staticTexts["Schedule the release"].waitForExistence(timeout: 12))
        capture("activity")
        app.buttons["Subscriptions"].tap()
        let edit = app.buttons["Manage subscription for Planning assistant"].firstMatch
        XCTAssertTrue(edit.waitForExistence(timeout: 10))
        capture("subscriptions")
        edit.tap()
        XCTAssertTrue(app.navigationBars["Subscription"].waitForExistence(timeout: 6))
        XCTAssertFalse(app.buttons["Save"].isEnabled)
        capture("filters")
        app.swipeUp()
        XCTAssertTrue(app.buttons["Add condition"].waitForExistence(timeout: 5))
        app.buttons["Add condition"].tap()
        XCTAssertTrue(app.buttons["Remove condition"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Save"].isEnabled)
        capture("conditions")
        app.buttons["Cancel"].tap()
        XCTAssertTrue(app.buttons["Discard changes"].waitForExistence(timeout: 5))
    }

    func testStopWatchConfirmation() {
        let app = launch("ready", large: true, screen: "watches")
        let stop = app.buttons["Stop watching example/mobile#18"]
        XCTAssertTrue(stop.waitForExistence(timeout: 10))
        stop.tap()
        XCTAssertTrue(app.alerts.buttons["Stop watching"].waitForExistence(timeout: 5))
        capture("stop-watch")
    }

    func testLiveRun() {
        let app = launch("live", large: true)
        XCTAssertTrue(app.buttons["Run history"].waitForExistence(timeout: 12))
        app.buttons["Run history"].tap()
        let review = app.buttons["Review live run"].firstMatch
        XCTAssertTrue(review.waitForExistence(timeout: 6))
        review.tap()
        XCTAssertTrue(app.staticTexts["Waiting for your response"].waitForExistence(timeout: 6))
        XCTAssertTrue(app.staticTexts["Which day should I use?"].exists)
        XCTAssertFalse(app.buttons["Submit"].isEnabled)
        capture("live-run")
    }

    func testEventSetup() {
        let app = launch("ready", screen: "event-setup")
        XCTAssertTrue(app.buttons["Add source"].waitForExistence(timeout: 12))
        capture("event-connections")
        app.buttons["Add source"].tap()
        XCTAssertTrue(app.navigationBars["Add source"].waitForExistence(timeout: 5))
        capture("source-form")
        app.terminate()
        let reader = launch("reader", large: true, screen: "event-setup")
        XCTAssertTrue(reader.staticTexts["Build notifications"].waitForExistence(timeout: 12))
        XCTAssertFalse(reader.buttons["Add source"].exists)
        XCTAssertFalse(reader.buttons["Share Build notifications"].exists)
        capture("event-reader")
    }

    func testReviewResponse() {
        let app = launch("ready", screen: "response-review")
        XCTAssertTrue(app.staticTexts["Which day should I use?"].waitForExistence(timeout: 12))
        capture("response-review")
        let answer = app.descendants(matching: .any)["Answer Which day should I use?"].firstMatch
        XCTAssertTrue(answer.waitForExistence(timeout: 5))
        answer.tap()
        answer.typeText("Monday")
        app.buttons["Submit"].tap()
        XCTAssertTrue(app.staticTexts["Decision submitted."].waitForExistence(timeout: 10))
        capture("response-submitted")
    }

    func testNewSchedule() {
        let app = launch("empty")
        let create = app.buttons["New schedule"]
        XCTAssertTrue(create.waitForExistence(timeout: 12))
        create.tap()
        XCTAssertTrue(app.navigationBars["New schedule"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Save"].isEnabled)
        capture("create")
        app.swipeUp()
        capture("create-end")
    }

    func testScheduleAccess() {
        let app = launch("ready")
        let row = app.buttons["schedule-digest"]
        XCTAssertTrue(row.waitForExistence(timeout: 12))
        row.tap()
        let access = app.buttons["Background access"]
        XCTAssertTrue(access.waitForExistence(timeout: 5))
        access.tap()
        XCTAssertTrue(app.switches["Read calendar"].firstMatch.waitForExistence(timeout: 8))
        capture("access")
    }

    func testEditSchedule() {
        let app = launch("ready")
        let row = app.buttons["schedule-digest"]
        XCTAssertTrue(row.waitForExistence(timeout: 12))
        row.tap()
        let edit = app.buttons["Edit schedule"]
        XCTAssertTrue(edit.waitForExistence(timeout: 5))
        edit.tap()
        XCTAssertTrue(app.navigationBars["Edit schedule"].waitForExistence(timeout: 5))
        let agent = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", "Fixture analyst"))
        XCTAssertTrue(agent.firstMatch.waitForExistence(timeout: 12))
        capture("edit")
        let toggle = app.switches["Enabled"].firstMatch
        XCTAssertTrue(toggle.waitForExistence(timeout: 5))
        // A form can expose both the row and its nested UISwitch. Use
        // the actual control when available, otherwise its trailing edge.
        let control = toggle.descendants(matching: .switch).firstMatch
        if control.exists {
            control.tap()
        } else {
            let frame = toggle.frame
            app.coordinate(withNormalizedOffset: .zero)
                .withOffset(CGVector(dx: frame.maxX - 32, dy: frame.midY)).tap()
        }
        if toggle.value as? String == "1", !app.buttons["Save"].isEnabled {
            toggle.coordinate(withNormalizedOffset: CGVector(dx: 1, dy: 0.5))
                .withOffset(CGVector(dx: -38, dy: 0)).tap()
        }
        XCTAssertEqual(toggle.value as? String, "0")
        XCTAssertTrue(app.buttons["Save"].wait(for: \.isEnabled, toEqual: true, timeout: 8))
        capture("edited")
        app.buttons["Cancel"].tap()
        XCTAssertTrue(app.buttons["Discard changes"].waitForExistence(timeout: 5))
        app.buttons["Discard changes"].tap()
        XCTAssertTrue(app.navigationBars["Schedule"].waitForExistence(timeout: 5))
    }

    func testSchedules() {
        let app = launch("ready")
        let row = app.buttons["schedule-digest"]
        XCTAssertTrue(row.waitForExistence(timeout: 12))
        capture("list")
        row.tap()
        let run = app.buttons["Run now"]
        XCTAssertTrue(run.waitForExistence(timeout: 5))
        capture("details")
        run.tap()
        let confirm = app.buttons["Start run"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 5))
        confirm.tap()
        XCTAssertTrue(app.staticTexts["Run started."].waitForExistence(timeout: 8))
        app.navigationBars.buttons.firstMatch.tap()
        app.buttons["Run history"].tap()
        XCTAssertTrue(app.staticTexts["Success"].waitForExistence(timeout: 8))
        capture("history")
    }

    func testReader() {
        let app = launch("reader", large: true)
        let row = app.buttons["schedule-digest"]
        XCTAssertTrue(row.waitForExistence(timeout: 12))
        capture("large")
        row.tap()
        XCTAssertTrue(app.navigationBars["Schedule"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Run now"].exists)
        XCTAssertFalse(app.buttons["Turn off"].exists)
        XCTAssertFalse(app.buttons["Edit schedule"].exists)
        capture("reader")
    }

    func testStates() {
        for (state, label) in [("empty", "No schedules"), ("error", "Couldn’t load schedules."),
                               ("loading", "Loading schedules")] {
            let app = launch(state)
            let item = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", label))
            XCTAssertTrue(item.firstMatch.waitForExistence(timeout: 12))
            capture(state)
            app.terminate()
        }
    }

    private func launch(_ state: String, large: Bool = false, screen: String = "schedules") -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-ui-test-fixtures", "-UIPreferredContentSizeCategoryName",
                               large ? "UICTContentSizeCategoryAccessibilityL" : "UICTContentSizeCategoryL"]
        app.launchEnvironment["AUDIT_SCREEN"] = screen
        app.launchEnvironment["AUDIT_STATE"] = state
        app.launch()
        return app
    }

    private func capture(_ name: String) {
        Thread.sleep(forTimeInterval: 0.8)
        let image = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        image.name = "audit-schedules-\(name)"
        image.lifetime = .keepAlways
        add(image)
    }
}
