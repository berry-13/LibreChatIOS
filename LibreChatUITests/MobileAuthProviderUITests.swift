import XCTest

/// Live probe of the mobile authorization-code sign-in against a deployed
/// LibreChat server (default https://chat.berry13.com, override with the
/// MOBILE_AUTH_SERVER environment variable of the test runner).
///
/// For each provider it opens sign-in, taps the provider button and checks
/// that the ASWebAuthenticationSession reaches that provider's real login
/// page. It never types credentials: the run stops at the provider page.
/// The server rejects authorize requests without an S256 code challenge or
/// with an unregistered redirect_uri, so reaching the provider also proves
/// the app sent an accepted PKCE request.
///
/// Excluded from regular CI; run by the manual "Mobile Auth Live Probe"
/// workflow only.
@MainActor
final class MobileAuthProviderUITests: XCTestCase {
    private struct Provider {
        let buttonName: String
        let host: String
        /// Login-page text that must render inside the web view.
        let markers: [String]
    }

    private static let errorMarkers = [
        "redirect_uri", "redirect uri", "mismatch", "Error 400", "invalid_request",
        "Invalid OAuth2", "not associated", "invalid_client", "Invalid callback",
        "unauthorized_client", "Access blocked"
    ]

    private var serverAddress: String {
        ProcessInfo.processInfo.environment["MOBILE_AUTH_SERVER"] ?? "https://chat.berry13.com"
    }

    func testGoogleReachesProviderLogin() throws {
        try probe(Provider(
            buttonName: "Google",
            host: "accounts.google.com",
            markers: ["Email or phone", "Sign in", "Create account"]
        ))
    }

    func testGitHubReachesProviderLogin() throws {
        try probe(Provider(
            buttonName: "Github",
            host: "github.com",
            markers: ["Sign in to GitHub", "Username or email address"]
        ))
    }

    func testDiscordReachesProviderLogin() throws {
        try probe(Provider(
            buttonName: "Discord",
            host: "discord.com",
            markers: ["Welcome back", "Email or Phone Number", "Log In", "Log in"]
        ))
    }

    func testOpenIDReachesProviderLogin() throws {
        try probe(Provider(
            buttonName: "OpenID Connect",
            host: "id.berry13.com",
            markers: ["passkey", "Pocket ID", "Sign in", "Authenticate"]
        ))
    }

    private func probe(_ provider: Provider) throws {
        continueAfterFailure = false
        let slug = provider.buttonName.lowercased().replacingOccurrences(of: " ", with: "-")
        let app = XCUIApplication()
        app.launchEnvironment["E2E_SERVER"] = serverAddress
        // The email keyboard would cover the lowest provider button.
        app.launchEnvironment["E2E_SKIP_AUTOFOCUS"] = "1"
        app.launch()

        let connect = element("connect-server", in: app)
        if connect.waitForExistence(timeout: 6) {
            snapshot("\(slug)-01-server-setup")
            connect.tap()
        }

        let button = app.buttons
            .matching(NSPredicate(format: "label == %@", "Continue with \(provider.buttonName)"))
            .firstMatch
        let buttonFound = button.waitForExistence(timeout: 30)
        snapshot("\(slug)-02-sign-in")
        XCTAssertTrue(
            buttonFound,
            "No 'Continue with \(provider.buttonName)' button; the server did not advertise it."
        )
        if !button.isHittable { app.swipeUp() }
        XCTAssertTrue(button.isHittable, "'Continue with \(provider.buttonName)' is not reachable.")
        button.tap()

        // Ephemeral sessions skip the consent alert, but accept it if a
        // future configuration brings it back.
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let consent = springboard.buttons["Continue"]
        if consent.waitForExistence(timeout: 3) {
            snapshot("\(slug)-03-consent")
            consent.tap()
        }

        // The in-app WKWebView fallback is used only when the server lacks the
        // mobile extension; its presence means the probe is not exercising
        // ASWebAuthenticationSession.
        let fallback = app.navigationBars["Sign in with \(provider.buttonName)"]
        XCTAssertFalse(
            fallback.waitForExistence(timeout: 2),
            "App fell back to the in-app web view: the server's mobile auth extension was not detected."
        )

        let result = waitForProviderPage(provider, app: app, timeout: 45)
        snapshot("\(slug)-04-provider-page")
        let dump = XCTAttachment(string: result.labels.joined(separator: "\n"))
        dump.name = "\(slug)-provider-page-labels"
        dump.lifetime = .keepAlways
        add(dump)

        if let error = result.error {
            XCTFail("\(provider.buttonName) rejected the request: \(error)")
        }
        XCTAssertNotNil(
            result.marker,
            "\(provider.buttonName) login page never appeared. Visible labels: "
                + result.labels.prefix(40).joined(separator: " | ")
        )
        if let marker = result.marker {
            let note = XCTAttachment(string: "Reached \(provider.buttonName) login page (matched '\(marker)').")
            note.name = "\(slug)-result"
            note.lifetime = .keepAlways
            add(note)
        }
        app.terminate()
    }

    private struct PageResult {
        var marker: String?
        var error: String?
        var labels: [String]
    }

    /// The authentication sheet is hosted out of process, so its web content
    /// may surface under the app or under SafariViewService depending on the
    /// OS release. Poll both until a provider or error marker shows up.
    private func waitForProviderPage(
        _ provider: Provider,
        app: XCUIApplication,
        timeout: TimeInterval
    ) -> PageResult {
        let hosts = [app, XCUIApplication(bundleIdentifier: "com.apple.SafariViewService")]
        let deadline = Date().addingTimeInterval(timeout)
        var web: [String] = []
        var chrome: [String] = []
        // Let the redirect chain settle before judging the first render.
        Thread.sleep(forTimeInterval: 4)
        while Date() < deadline {
            web = hosts.flatMap { webLabels(in: $0) }
            // The sheet header (outside the web view) only corroborates the
            // host; success needs login-page content rendered in the web view.
            chrome = hosts.flatMap { chromeLabels(in: $0) }
            if let error = web.first(where: { label in
                Self.errorMarkers.contains { label.localizedCaseInsensitiveContains($0) }
            }) {
                return PageResult(marker: nil, error: error, labels: web + chrome)
            }
            if let marker = provider.markers.first(where: { marker in
                web.contains { $0.localizedCaseInsensitiveContains(marker) }
            }) {
                let sawHost = (web + chrome).contains { $0.localizedCaseInsensitiveContains(provider.host) }
                return PageResult(
                    marker: sawHost ? "\(marker) on \(provider.host)" : "\(marker) (host not shown)",
                    error: nil,
                    labels: web + chrome
                )
            }
            Thread.sleep(forTimeInterval: 2)
        }
        return PageResult(marker: nil, error: nil, labels: web + chrome)
    }

    private func webLabels(in host: XCUIApplication) -> [String] {
        guard host.state == .runningForeground || host.state == .runningBackground else { return [] }
        let webViews = host.webViews
        guard webViews.count > 0 else { return [] }
        // One snapshot per web view: querying elements one by one is far too
        // slow on large provider pages.
        return (0..<webViews.count).flatMap { index in
            Self.labels(in: webViews.element(boundBy: index).debugDescription)
        }
    }

    /// The sheet's header shows the provider host outside the web view.
    private func chromeLabels(in host: XCUIApplication) -> [String] {
        guard host.state == .runningForeground || host.state == .runningBackground else { return [] }
        return Self.labels(in: host.debugDescription)
    }

    private static func labels(in snapshot: String) -> [String] {
        let pattern = try? NSRegularExpression(pattern: "(?:label|value|placeholderValue): '([^']+)'")
        let range = NSRange(snapshot.startIndex..., in: snapshot)
        return (pattern?.matches(in: snapshot, range: range) ?? []).compactMap { match in
            Range(match.range(at: 1), in: snapshot).map { String(snapshot[$0]) }
        }
    }

    private func element(_ identifier: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }

    private func snapshot(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}

/// Full OpenID sign-in against a LibreChat server running on the same host as
/// the simulator, with a mock identity provider (see
/// `.github/mock-oidc`). Unlike the live probe it signs in: the mock's login
/// page has one button, and the seeded LibreChat user matches its account.
///
/// Excluded from regular CI; run by the manual "Mobile Auth Mock Sign-In"
/// workflow only.
@MainActor
final class MobileAuthMockIdPUITests: XCTestCase {
    private static let seededConversationID = "00000000-0000-4000-8000-0000000000a1"

    private var serverAddress: String {
        ProcessInfo.processInfo.environment["MOBILE_AUTH_SERVER"] ?? "http://localhost:3080"
    }

    func testOpenIDSignInWithMockProvider() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["E2E_SERVER"] = serverAddress
        app.launchEnvironment["E2E_SKIP_AUTOFOCUS"] = "1"
        app.launch()

        let connect = element("connect-server", in: app)
        if connect.waitForExistence(timeout: 6) {
            snapshot("01-server-setup")
            connect.tap()
        }

        let openID = app.buttons
            .matching(NSPredicate(format: "label == %@", "Continue with OpenID Connect"))
            .firstMatch
        XCTAssertTrue(openID.waitForExistence(timeout: 30), "The server did not advertise OpenID sign-in.")
        snapshot("02-sign-in")
        if !openID.isHittable { app.swipeUp() }
        openID.tap()

        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let consent = springboard.buttons["Continue"]
        if consent.waitForExistence(timeout: 3) {
            snapshot("03-consent")
            consent.tap()
        }

        // The sheet is hosted out of process; its web view surfaces under the
        // app or under SafariViewService depending on the OS release.
        let hosts = [app, XCUIApplication(bundleIdentifier: "com.apple.SafariViewService")]
        let signInButton = "Sign in as Mock User"
        var target: XCUIElement?
        // Safari's first start on a CI runner can stall on Apple service lookups.
        let deadline = Date().addingTimeInterval(150)
        while target == nil, Date() < deadline {
            target = hosts
                .map { $0.webViews.buttons[signInButton] }
                .first { $0.exists && $0.isHittable }
            if target == nil { Thread.sleep(forTimeInterval: 2) }
        }
        snapshot("04-mock-provider-login")
        guard let target else {
            let dump = XCTAttachment(string: hosts.map(\.debugDescription).joined(separator: "\n\n"))
            dump.name = "mock-provider-page-tree"
            dump.lifetime = .keepAlways
            add(dump)
            return XCTFail("The mock provider's login page never appeared in the sign-in sheet.")
        }
        target.tap()

        let signedIn = element("signed-in-root", in: app)
        let landed = signedIn.waitForExistence(timeout: 90)
        snapshot("05-after-sign-in")
        XCTAssertTrue(landed, "The app never reached the signed-in screen after the mock provider login.")

        // A signed-in API call: the sidebar lists the conversation seeded for
        // this user, which the server only returns for a valid bearer token.
        // A fresh sign-in lands on the placeholder canvas, whose own button
        // opens the sidebar; the chat top bar has another.
        let opener = element("open-sidebar-button", in: app)
        let placeholderOpener = element("placeholder-open-sidebar", in: app)
        if opener.waitForExistence(timeout: 8) && opener.isHittable {
            opener.tap()
        } else if placeholderOpener.waitForExistence(timeout: 20) {
            placeholderOpener.tap()
        }
        let conversation = element("conversation-\(Self.seededConversationID)", in: app)
        let listed = conversation.waitForExistence(timeout: 30) && conversation.isHittable
        snapshot("06-signed-in-conversations")
        XCTAssertTrue(listed, "The seeded conversation was not visible in the sidebar; the signed-in API call failed.")
    }

    private func element(_ identifier: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }

    private func snapshot(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
