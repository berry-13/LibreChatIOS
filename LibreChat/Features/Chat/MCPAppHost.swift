import Foundation
import LibreChatDomain
import LibreChatProtocol
import Observation
import UIKit
import WebKit

/// An action an App asked the host to take. Nothing runs until the user
/// approves it.
struct MCPAppAction: Identifiable, Equatable {
    enum Kind: Equatable {
        case tool(name: String, argumentsText: String)
        case message(text: String)
    }

    let id = UUID()
    let serverName: String
    let kind: Kind
}

/// What every App view in one chat shares: the policy, the server
/// callbacks, the open-view budget and the chat's send path.
@MainActor
final class MCPAppEnvironment {
    let policy: MCPAppsPolicy
    let repository: any MCPAppRepository
    let sendMessage: @MainActor (String) -> Bool
    private var activeViews: Set<String> = []

    init(policy: MCPAppsPolicy, repository: any MCPAppRepository, sendMessage: @escaping @MainActor (String) -> Bool) {
        self.policy = policy
        self.repository = repository
        self.sendMessage = sendMessage
    }

    func reserveView(_ key: String) -> Bool {
        if activeViews.contains(key) { return true }
        guard activeViews.count < policy.maxActiveViews else { return false }
        activeViews.insert(key)
        return true
    }

    func releaseView(_ key: String) {
        activeViews.remove(key)
    }
}

/// The App Bridge host for one App view. The App runs in the deployment's
/// sandbox origin inside a host page this object owns; that page relays
/// JSON-RPC between the sandbox frame and here, as the web host's iframe
/// transport does.
@MainActor
@Observable
final class MCPAppHost: NSObject {
    enum Status: Equatable {
        case loading
        case ready
        case failed
        case timedOut
        case tornDown
    }

    static let protocolVersion = "2026-01-26"
    static let revealTimeout: Duration = .seconds(20)
    private static let handlerName = "mcpApp"

    private(set) var status: Status = .loading
    private(set) var height: Double?
    var pendingAction: MCPAppAction?
    /// Cancelling one request pauses the rest until the App is reopened.
    private(set) var actionsPaused = false

    @ObservationIgnored let webView: WKWebView
    @ObservationIgnored private let resource: MCPAppResource
    @ObservationIgnored private let environment: MCPAppEnvironment
    @ObservationIgnored private let openURL: @MainActor (URL) -> Void
    @ObservationIgnored private var hostOrigin: URL?
    @ObservationIgnored private var resolved: LibreChatMCPApps.ResolvedDocument?
    @ObservationIgnored private var effectiveCSP: MCPAppCSP?
    @ObservationIgnored private var resourceSent = false
    @ObservationIgnored private var initialized = false
    @ObservationIgnored private var closed = false
    @ObservationIgnored private var tasks: [Task<Void, Never>] = []
    @ObservationIgnored private var actionContinuation: CheckedContinuation<Bool, Never>?
    @ObservationIgnored private var nextRequestID = 1
    @ObservationIgnored private var hostContext: [String: JSONValue] = [:]

    init(resource: MCPAppResource, environment: MCPAppEnvironment, openURL: @escaping @MainActor (URL) -> Void) {
        self.resource = resource
        self.environment = environment
        self.openURL = openURL
        let configuration = WKWebViewConfiguration()
        // Nothing the App does persists or reaches the app's own session.
        configuration.websiteDataStore = .nonPersistent()
        configuration.allowsInlineMediaPlayback = true
        webView = WKWebView(frame: .zero, configuration: configuration)
        webView.isOpaque = false
        webView.backgroundColor = .clear
        webView.scrollView.isScrollEnabled = false
        webView.scrollView.bounces = false
        super.init()
        configuration.userContentController.add(WeakScriptHandler(self), name: Self.handlerName)
        webView.navigationDelegate = self
        webView.uiDelegate = self
    }

    // MARK: Lifecycle

    func start(width: Double, dark: Bool) {
        guard !closed, tasks.isEmpty else { return }
        hostContext = makeHostContext(width: width, dark: dark)
        tasks.append(Task { [weak self] in
            try? await Task.sleep(for: Self.revealTimeout)
            guard let self, self.status == .loading else { return }
            self.status = .timedOut
        })
        tasks.append(Task { [weak self] in await self?.load() })
    }

    func close() {
        guard !closed else { return }
        if initialized {
            sendRequest("ui/resource-teardown", params: .object([:]))
        }
        closed = true
        cancelPendingAction()
        tasks.forEach { $0.cancel() }
        tasks = []
        webView.configuration.userContentController.removeScriptMessageHandler(forName: Self.handlerName)
        webView.stopLoading()
        webView.loadHTMLString("", baseURL: nil)
    }

    func updateContext(width: Double, dark: Bool) {
        let next = makeHostContext(width: width, dark: dark)
        guard next != hostContext else { return }
        hostContext = next
        guard initialized, !closed else { return }
        sendNotification("ui/notifications/host-context-changed", params: .object(next))
    }

    func resolveAction(_ approved: Bool) {
        if !approved { actionsPaused = true }
        pendingAction = nil
        actionContinuation?.resume(returning: approved)
        actionContinuation = nil
    }

    private func cancelPendingAction() {
        pendingAction = nil
        actionContinuation?.resume(returning: false)
        actionContinuation = nil
    }

    private func load() async {
        let origin = await environment.repository.mcpAppHostOrigin
        guard !closed else { return }
        guard let sandbox = MCPAppSecurity.sandboxURL(environment.policy.sandboxURL, hostOrigin: origin),
              let serverName = resource.serverName, let binding = resource.serverBinding, !binding.isEmpty else {
            status = .failed
            return
        }
        hostOrigin = origin
        do {
            resolved = try await resolveDocument(serverName: serverName, binding: binding)
        } catch {
            guard !closed else { return }
            status = .failed
            return
        }
        guard !closed, let resolved else { return }
        let (url, applied) = MCPAppSecurity.sandboxURL(sandbox, csp: resolved.csp, limits: environment.policy.cspLimits)
        effectiveCSP = applied
        webView.loadHTMLString(Self.hostPage(sandboxURL: url, allow: resolved.permissions?.allowAttribute), baseURL: origin)
    }

    private func resolveDocument(serverName: String, binding: String) async throws -> LibreChatMCPApps.ResolvedDocument {
        let repository = environment.repository
        if let html = resource.inlineHTML {
            // Persisted HTML still needs its server binding to be current.
            guard try await repository.validateMCPApp(serverName: serverName, serverBinding: binding) else {
                throw MCPAppHostError.invalidBinding
            }
            return LibreChatMCPApps.ResolvedDocument(html: html, csp: resource.csp, permissions: resource.permissions)
        }
        let result = try await repository.readMCPAppResource(serverName: serverName, serverBinding: binding, uri: resource.uri)
        guard let document = LibreChatMCPApps.document(fromReadResult: result, uri: resource.uri) else {
            throw MCPAppHostError.missingDocument
        }
        return document
    }

    // MARK: Bridge

    fileprivate func receive(_ body: Any, frame: WKFrameInfo) {
        guard !closed, frame.isMainFrame, let hostOrigin,
              MCPAppSecurity.origin(of: hostOrigin) == originString(frame.securityOrigin),
              let text = body as? String, let data = text.data(using: .utf8),
              let message = try? JSONDecoder().decode(JSONValue.self, from: data).objectValue,
              message["jsonrpc"]?.stringValue == "2.0" else { return }
        let id = message["id"]
        let params = message["params"] ?? .object([:])
        guard let method = message["method"]?.stringValue else { return }
        if let id, id != .null {
            tasks.append(Task { [weak self] in
                guard let self else { return }
                let reply = await self.handleRequest(method, params: params)
                guard !self.closed else { return }
                switch reply {
                case let .success(result):
                    self.post(.object(["jsonrpc": .string("2.0"), "id": id, "result": result]))
                case let .failure(code, text):
                    self.post(.object([
                        "jsonrpc": .string("2.0"),
                        "id": id,
                        "error": .object(["code": .number(Double(code)), "message": .string(text)]),
                    ]))
                }
            })
        } else {
            handleNotification(method, params: params)
        }
    }

    private enum Reply {
        case success(JSONValue)
        case failure(Int, String)
    }

    private func handleRequest(_ method: String, params: JSONValue) async -> Reply {
        let object = params.objectValue ?? [:]
        guard let serverName = resource.serverName, let binding = resource.serverBinding else {
            return .failure(-32603, "MCP App is unavailable")
        }
        let repository = environment.repository
        switch method {
        case "ui/initialize":
            // One supported version: whatever the App asks for, it gets this one.
            return .success(.object([
                "protocolVersion": .string(Self.protocolVersion),
                "hostInfo": .object(["name": .string("LibreChat"), "version": .string("1.0.0")]),
                "hostCapabilities": .object([
                    "openLinks": .object([:]),
                    "logging": .object([:]),
                    "serverTools": .object([:]),
                    "serverResources": .object([:]),
                    "message": .object(["text": .object([:])]),
                ]),
                "hostContext": .object(hostContext),
            ]))
        case "ping":
            return .success(.object([:]))
        case "ui/open-link":
            guard let raw = object["url"]?.stringValue, let url = URL(string: raw),
                  MCPAppSecurity.isAllowedLink(url, csp: effectiveCSP, limits: environment.policy.cspLimits) else {
                return .success(.object(["isError": .bool(true)]))
            }
            openURL(url)
            return .success(.object([:]))
        case "tools/call":
            let denied = JSONValue.object(["content": .array([]), "isError": .bool(true)])
            guard let toolName = object["name"]?.stringValue else { return .success(denied) }
            // Snapshot the arguments the user sees: the App cannot change them while waiting.
            let arguments = object["arguments"] ?? .object([:])
            guard arguments.objectValue != nil,
                  let argumentsText = LibreChatMCPApps.jsonString(arguments),
                  argumentsText.count <= environment.policy.maxActionPreviewChars else {
                return .success(denied)
            }
            let action = MCPAppAction(serverName: serverName, kind: .tool(name: toolName, argumentsText: argumentsText))
            guard await requestApproval(action) else { return .success(denied) }
            do {
                return .success(try await repository.callMCPAppTool(
                    serverName: serverName,
                    serverBinding: binding,
                    toolName: toolName,
                    arguments: arguments
                ))
            } catch {
                return .success(denied)
            }
        case "resources/read":
            guard let uri = object["uri"]?.stringValue else { return .failure(-32602, "Missing uri") }
            return await forward { try await repository.readMCPAppResource(serverName: serverName, serverBinding: binding, uri: uri) }
        case "resources/list":
            let cursor = object["cursor"]?.stringValue
            return await forward {
                try await repository.listMCPAppResources(serverName: serverName, serverBinding: binding, cursor: cursor)
            }
        case "resources/templates/list":
            let cursor = object["cursor"]?.stringValue
            return await forward {
                try await repository.listMCPAppResourceTemplates(
                    serverName: serverName,
                    serverBinding: binding,
                    cursor: cursor
                )
            }
        case "ui/message":
            let text = (object["content"]?.arrayValue ?? []).compactMap { block -> String? in
                guard let block = block.objectValue, block["type"]?.stringValue == "text" else { return nil }
                return block["text"]?.stringValue
            }.joined(separator: "\n")
            guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  text.count <= environment.policy.maxActionPreviewChars else {
                return .success(.object(["isError": .bool(true)]))
            }
            let action = MCPAppAction(serverName: serverName, kind: .message(text: text))
            guard await requestApproval(action), !closed, environment.sendMessage(text) else {
                return .success(.object(["isError": .bool(true)]))
            }
            return .success(.object([:]))
        default:
            return .failure(-32601, "Method not found")
        }
    }

    private func forward(_ operation: () async throws -> JSONValue) async -> Reply {
        guard !closed else { return .failure(-32603, "MCP App View is closed") }
        do {
            return .success(try await operation())
        } catch {
            return .failure(-32603, "MCP App request failed")
        }
    }

    private func requestApproval(_ action: MCPAppAction) async -> Bool {
        guard !closed, !actionsPaused, pendingAction == nil else { return false }
        return await withCheckedContinuation { continuation in
            actionContinuation = continuation
            pendingAction = action
        }
    }

    private func handleNotification(_ method: String, params: JSONValue) {
        let object = params.objectValue ?? [:]
        switch method {
        case "ui/notifications/sandbox-proxy-ready":
            sendResource()
        case "ui/notifications/initialized":
            guard !initialized else { return }
            initialized = true
            if status == .loading || status == .timedOut { status = .ready }
            // Apps expect the tool input once before the result, even with no arguments.
            sendNotification("ui/notifications/tool-input", params: .object([
                "arguments": resource.toolArgumentsJSON.flatMap(Self.decode) ?? .object([:]),
            ]))
            if let result = resource.toolResultJSON.flatMap(Self.decode) {
                sendNotification("ui/notifications/tool-result", params: result)
            }
        case "ui/notifications/size-changed":
            if let height = MCPAppSecurity.clampedHeight(object["height"]?.doubleValue) {
                self.height = height
            }
        case "ui/notifications/request-teardown":
            cancelPendingAction()
            close()
            status = .tornDown
        default:
            break
        }
    }

    private func sendResource() {
        guard !resourceSent, let resolved else { return }
        resourceSent = true
        var params: [String: JSONValue] = [
            "html": .string(resolved.html),
            "sandbox": .string("allow-scripts allow-forms"),
        ]
        if let effectiveCSP, let data = try? JSONEncoder().encode(effectiveCSP),
           let csp = try? JSONDecoder().decode(JSONValue.self, from: data) {
            params["csp"] = csp
        }
        if let permissions = resolved.permissions {
            var granted: [String: JSONValue] = [:]
            if permissions.geolocation { granted["geolocation"] = .object([:]) }
            if permissions.clipboardWrite { granted["clipboardWrite"] = .object([:]) }
            params["permissions"] = .object(granted)
        }
        sendNotification("ui/notifications/sandbox-resource-ready", params: .object(params))
    }

    private func sendNotification(_ method: String, params: JSONValue) {
        post(.object(["jsonrpc": .string("2.0"), "method": .string(method), "params": params]))
    }

    private func sendRequest(_ method: String, params: JSONValue) {
        let id = nextRequestID
        nextRequestID += 1
        post(.object([
            "jsonrpc": .string("2.0"),
            "id": .number(Double(id)),
            "method": .string(method),
            "params": params,
        ]))
    }

    private func post(_ message: JSONValue) {
        guard let json = LibreChatMCPApps.jsonString(message),
              let literal = LibreChatMCPApps.jsonString(.string(json)) else { return }
        webView.evaluateJavaScript("window.__mcpSend && window.__mcpSend(\(literal));", completionHandler: nil)
    }

    // MARK: Helpers

    private func makeHostContext(width: Double, dark: Bool) -> [String: JSONValue] {
        [
            "theme": .string(dark ? "dark" : "light"),
            "platform": .string("mobile"),
            "locale": .string(Locale.current.identifier(.bcp47)),
            "timeZone": .string(TimeZone.current.identifier),
            "displayMode": .string("inline"),
            "availableDisplayModes": .array([.string("inline")]),
            "containerDimensions": .object([
                "width": .number(width.rounded()),
                "maxHeight": .number(MCPAppSecurity.maximumViewHeight),
            ]),
        ]
    }

    private func originString(_ origin: WKSecurityOrigin) -> String? {
        var components = URLComponents()
        components.scheme = origin.protocol
        components.host = origin.host
        if origin.port != 0 { components.port = origin.port }
        return components.url.flatMap(MCPAppSecurity.origin(of:))
    }

    private static func decode(_ json: String) -> JSONValue? {
        json.data(using: .utf8).flatMap { try? JSONDecoder().decode(JSONValue.self, from: $0) }
    }

    /// The trusted parent of the sandbox frame. It forwards only messages
    /// from that frame at the sandbox origin, and posts only to it.
    private static func hostPage(sandboxURL: URL, allow: String?) -> String {
        let src = LibreChatMCPApps.jsonString(.string(sandboxURL.absoluteString)) ?? "\"\""
        let allowLiteral = allow.flatMap { LibreChatMCPApps.jsonString(.string($0)) } ?? "null"
        return """
        <!doctype html>
        <html><head><meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1, maximum-scale=1">
        <style>html,body{margin:0;padding:0;width:100%;height:100%;overflow:hidden;background:transparent}\
        iframe{border:0;width:100%;height:100%;display:block;background:transparent}</style>
        </head><body><script>
        (function () {
          'use strict';
          var src = \(src);
          var origin = new URL(src).origin;
          var handler = window.webkit.messageHandlers.\(handlerName);
          var frame = document.createElement('iframe');
          frame.setAttribute('sandbox', 'allow-scripts allow-same-origin allow-forms');
          var allow = \(allowLiteral);
          if (allow) frame.setAttribute('allow', allow);
          window.addEventListener('message', function (event) {
            if (event.source !== frame.contentWindow || event.origin !== origin) return;
            var data = event.data;
            if (!data || data.jsonrpc !== '2.0') return;
            try { handler.postMessage(JSON.stringify(data)); } catch (e) {}
          });
          window.__mcpSend = function (json) {
            if (frame.contentWindow) frame.contentWindow.postMessage(JSON.parse(json), origin);
          };
          frame.src = src;
          document.body.appendChild(frame);
        })();
        </script></body></html>
        """
    }
}

private enum MCPAppHostError: Error {
    case invalidBinding
    case missingDocument
}

extension MCPAppHost: WKNavigationDelegate, WKUIDelegate {
    /// The host page never navigates; frames inside it are bounded by the
    /// sandbox policy.
    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
    ) {
        let isMainFrame = navigationAction.targetFrame?.isMainFrame ?? false
        if isMainFrame, navigationAction.navigationType != .other {
            decisionHandler(.cancel)
        } else {
            decisionHandler(.allow)
        }
    }

    /// No pop-ups: links leave only through `ui/open-link`.
    func webView(
        _ webView: WKWebView,
        createWebViewWith configuration: WKWebViewConfiguration,
        for navigationAction: WKNavigationAction,
        windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        nil
    }
}

/// WKUserContentController retains its handlers; this keeps the host free.
private final class WeakScriptHandler: NSObject, WKScriptMessageHandler {
    weak var host: MCPAppHost?

    init(_ host: MCPAppHost) {
        self.host = host
    }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        let body = message.body
        let frame = message.frameInfo
        MainActor.assumeIsolated {
            host?.receive(body, frame: frame)
        }
    }
}
