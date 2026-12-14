import XCTest

/// A screenshot tour for owner previews, run by the manual iOS Preview
/// workflow. Fixture data only (`-ui-preview`): no server, no accounts. Each
/// screen is its own test so one missing control does not hide the rest.
@MainActor
final class PreviewTourUITests: XCTestCase {
    private let app = XCUIApplication()

    private func launch() {
        continueAfterFailure = true
        app.launchArguments = ["-ui-test-fixtures", "-ui-preview"]
        app.launch()
        XCTAssertTrue(app.otherElements["signed-in-root"].waitForExistence(timeout: 10))
    }

    func test01ConversationList() {
        launch()
        openDrawer()
        shot("01-conversation-list")
    }

    func test02ChatWithContextMeter() {
        launch()
        openConversation()
        pause(1.5)
        shot("02-chat-context-meter")
        let meter = element("context-usage")
        if meter.waitForExistence(timeout: 5) {
            meter.tap()
            pause(1)
            shot("03-context-usage-sheet")
        }
    }

    func test04ConversationMenuPullRequestAndTrace() {
        launch()
        openConversation()
        pause(2)
        let actions = element("conversation-actions")
        guard actions.waitForExistence(timeout: 5) else { return shot("04-conversation-menu-missing") }
        actions.tap()
        pause(0.8)
        shot("04-conversation-menu")
        let pullRequest = element("pull-request-menu-item")
        if pullRequest.waitForExistence(timeout: 3) {
            pullRequest.tap()
            pause(1.5)
            shot("05-pull-request-card")
            app.swipeDown(velocity: .fast)
            pause(1)
            actions.tap()
            pause(0.8)
        }
        let trace = app.buttons["View trace"]
        if trace.waitForExistence(timeout: 3) {
            trace.tap()
            pause(2)
            shot("06-trace-ledger")
            let row = app.cells.element(boundBy: 0)
            if row.waitForExistence(timeout: 3) {
                row.tap()
                pause(1.5)
                shot("07-trace-record")
            }
        }
    }

    func test08Insights() {
        launch()
        openSettings()
        guard tapRow("Insights") else { return shot("08-insights-missing") }
        pause(2.5)
        shot("08-insights")
        app.swipeUp()
        pause(1)
        shot("09-insights-more")
    }

    func test10CodeEnvironments() {
        launch()
        openSettings()
        guard tapRow("Code environments") else { return shot("10-code-environments-missing") }
        pause(2.5)
        shot("10-code-environments")
    }

    func test11AdminSettings() {
        launch()
        openSettings()
        guard tapRow("Admin Settings") else { return shot("11-admin-settings-missing") }
        pause(1.5)
        shot("11-admin-settings")
        if tapRow("Prompts") {
            pause(2)
            shot("12-admin-settings-prompts")
        }
    }

    func test13PullRequestAccount() {
        launch()
        openSettings()
        guard tapRow("Sign-in and security") else { return shot("13-security-missing") }
        pause(2)
        for _ in 0..<3 where !app.staticTexts["preview-user"].exists { app.swipeUp() }
        pause(1)
        shot("13-pull-request-account")
    }

    func test14Settings() {
        launch()
        openSettings()
        shot("14-settings")
        app.swipeUp()
        pause(0.8)
        shot("15-settings-more")
    }

    // MARK: - Navigation

    private func openDrawer() {
        let opener = app.buttons["placeholder-open-sidebar"]
        if opener.waitForExistence(timeout: 5) { opener.tap() }
        _ = app.buttons["conversation-fixture-conversation"].waitForExistence(timeout: 5)
        pause(0.8)
    }

    private func openConversation() {
        openDrawer()
        let row = app.buttons["conversation-fixture-conversation"]
        if row.waitForExistence(timeout: 5) { row.tap() }
        _ = app.scrollViews["chat-view-fixture-conversation"].waitForExistence(timeout: 5)
    }

    private func openSettings() {
        openDrawer()
        let account = app.buttons["account-menu-button"]
        if account.waitForExistence(timeout: 5) { account.tap() }
        pause(1.5)
    }

    /// Scrolls the current list until a row with this label shows, then opens it.
    private func tapRow(_ label: String) -> Bool {
        let row = app.buttons[label].firstMatch
        for _ in 0..<8 where !(row.exists && row.isHittable) {
            app.swipeUp()
        }
        guard row.exists, row.isHittable else { return false }
        row.tap()
        return true
    }

    private func element(_ identifier: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }

    private func pause(_ seconds: TimeInterval) {
        Thread.sleep(forTimeInterval: seconds)
    }

    private func shot(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
