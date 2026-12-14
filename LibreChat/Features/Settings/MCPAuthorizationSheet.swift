import LibreChatProtocol
import SwiftUI
import WebKit

/// How an MCP OAuth attempt ended in the web view.
enum MCPAuthorizationResult: Equatable {
    case succeeded
    case failed(String)
}

/// Runs an MCP server's OAuth flow in a throwaway web view. The server's
/// callback checks a binding cookie that reinitialize set on the app's jar, so
/// those cookies are copied in first; the flow ends when the server redirects
/// to its own `/oauth/success` or `/oauth/error` page, which is never loaded.
struct MCPAuthorizationSheet: View {
    let serverTitle: String
    let authorizationURL: URL
    let origin: URL
    let cookies: [StoredCookie]
    let onFinish: @MainActor (MCPAuthorizationResult?) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var loadFailed = false

    var body: some View {
        NavigationStack {
            Group {
                if loadFailed {
                    ContentUnavailableView(
                        "Couldn’t open sign-in",
                        systemImage: "safari",
                        description: Text("The provider page failed to load. Check the connection and try again.")
                    )
                } else {
                    MCPAuthorizationWebView(
                        startURL: authorizationURL,
                        origin: origin,
                        cookies: cookies,
                        onResult: { result in
                            dismiss()
                            onFinish(result)
                        },
                        onFailure: { loadFailed = true }
                    )
                    .ignoresSafeArea(edges: .bottom)
                }
            }
            .navigationTitle("Connect \(serverTitle)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        dismiss()
                        onFinish(nil)
                    }
                }
            }
        }
        .interactiveDismissDisabled()
    }
}

private struct MCPAuthorizationWebView: UIViewRepresentable {
    let startURL: URL
    let origin: URL
    let cookies: [StoredCookie]
    let onResult: @MainActor (MCPAuthorizationResult) -> Void
    let onFailure: @MainActor () -> Void

    /// The landing the server redirects to, under the deployment's base path.
    static func landing(for url: URL, origin: URL) -> MCPAuthorizationResult? {
        guard url.scheme?.lowercased() == origin.scheme?.lowercased(),
              url.host()?.lowercased() == origin.host()?.lowercased(),
              url.port == origin.port else { return nil }
        var base = origin.path
        while base.hasSuffix("/") { base.removeLast() }
        switch url.path {
        case base + "/oauth/success":
            return .succeeded
        case base + "/oauth/error":
            let reason = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                .queryItems?.first { $0.name == "error" }?.value
            return .failed(reason.map { "Authorization failed: \($0)." } ?? "Authorization failed.")
        default:
            return nil
        }
    }

    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.navigationDelegate = context.coordinator
        let store = configuration.websiteDataStore.httpCookieStore
        let httpCookies = cookies.compactMap(Self.httpCookie)
        let startURL = startURL
        Task { @MainActor in
            for cookie in httpCookies {
                await store.setCookie(cookie)
            }
            webView.load(URLRequest(url: startURL))
        }
        return webView
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    static func httpCookie(_ cookie: StoredCookie) -> HTTPCookie? {
        var properties: [HTTPCookiePropertyKey: Any] = [
            .name: cookie.name,
            .value: cookie.value,
            .domain: cookie.domain,
            .path: cookie.path
        ]
        if cookie.isSecure { properties[.secure] = "TRUE" }
        if let expiresAt = cookie.expiresAt { properties[.expires] = expiresAt }
        if cookie.isHTTPOnly { properties[HTTPCookiePropertyKey("HttpOnly")] = "TRUE" }
        return HTTPCookie(properties: properties)
    }

    final class Coordinator: NSObject, WKNavigationDelegate {
        private let parent: MCPAuthorizationWebView
        private var finished = false

        init(parent: MCPAuthorizationWebView) {
            self.parent = parent
        }

        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationAction: WKNavigationAction,
            decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
        ) {
            guard navigationAction.targetFrame?.isMainFrame == true,
                  let url = navigationAction.request.url,
                  let result = MCPAuthorizationWebView.landing(for: url, origin: parent.origin) else {
                decisionHandler(.allow)
                return
            }
            decisionHandler(.cancel)
            guard !finished else { return }
            finished = true
            let onResult = parent.onResult
            Task { @MainActor in onResult(result) }
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            report(error)
        }

        func webView(
            _ webView: WKWebView,
            didFailProvisionalNavigation navigation: WKNavigation!,
            withError error: Error
        ) {
            report(error)
        }

        private func report(_ error: Error) {
            let nsError = error as NSError
            // A cancelled landing and the policy cancel itself are not failures.
            guard !finished,
                  nsError.code != NSURLErrorCancelled,
                  !(nsError.domain == WKError.errorDomain && nsError.code == 102) else { return }
            let onFailure = parent.onFailure
            Task { @MainActor in onFailure() }
        }
    }
}
