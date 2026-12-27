import LibreChatDomain
import SwiftUI
import WebKit

private struct MCPAppEnvironmentKey: EnvironmentKey {
    static let defaultValue: MCPAppEnvironment? = nil
}

extension EnvironmentValues {
    /// Set by an interactive chat; shared transcripts leave it nil.
    var mcpAppEnvironment: MCPAppEnvironment? {
        get { self[MCPAppEnvironmentKey.self] }
        set { self[MCPAppEnvironmentKey.self] = newValue }
    }
}

/// One MCP App under its tool call: closed until the user opens it, as on
/// the web, so a transcript never starts Apps by itself.
struct MCPAppCard: View {
    let resource: MCPAppResource

    @Environment(\.mcpAppEnvironment) private var environment
    @State private var viewKey = UUID().uuidString
    @State private var isOpen = false
    @State private var atCapacity = false

    private var toolName: String { resource.toolName ?? "App" }

    var body: some View {
        if let environment, environment.policy.enabled {
            VStack(alignment: .leading, spacing: 8) {
                if isOpen {
                    Button("Close app") { close(environment) }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .accessibilityLabel("Close app: \(toolName)")
                    MCPAppFrameView(resource: resource, environment: environment) {
                        close(environment)
                    }
                } else {
                    HStack(spacing: 12) {
                        Label(toolName, systemImage: "square.grid.2x2")
                            .lineLimit(1)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Button("Open app") { open(environment) }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .accessibilityLabel("Open app: \(toolName)")
                    }
                    .padding(12)
                    .background(.fill.quaternary, in: RoundedRectangle(cornerRadius: 12))
                    if atCapacity {
                        Text("Close another app before opening this one.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            // An App scrolled out of the lazy transcript closes, so reopening
            // it has to win a view slot again.
            .onDisappear { close(environment) }
        }
    }

    private func open(_ environment: MCPAppEnvironment) {
        guard environment.reserveView(viewKey) else {
            atCapacity = true
            return
        }
        atCapacity = false
        isOpen = true
    }

    private func close(_ environment: MCPAppEnvironment) {
        environment.releaseView(viewKey)
        isOpen = false
        atCapacity = false
    }
}

private struct MCPAppFrameView: View {
    let resource: MCPAppResource
    let environment: MCPAppEnvironment
    let onTornDown: () -> Void

    static let defaultHeight: Double = 320

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.openURL) private var openURL
    @State private var host: MCPAppHost?
    @State private var width: Double = 0

    var body: some View {
        ZStack {
            if let host {
                MCPAppWebView(webView: host.webView)
                    .opacity(host.status == .ready ? 1 : 0)
                switch host.status {
                case .loading:
                    ProgressView()
                case .failed, .timedOut:
                    VStack(spacing: 8) {
                        Text(host.status == .failed
                            ? "Interactive view could not be loaded."
                            : "Interactive view failed to load.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                        Button("Try again") { restart() }
                            .buttonStyle(.bordered)
                    }
                    .padding()
                case .ready, .tornDown:
                    EmptyView()
                }
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: host?.height ?? Self.defaultHeight)
        .background(.fill.quaternary, in: RoundedRectangle(cornerRadius: 12))
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("MCP App: \(resource.toolName ?? "")")
        .onGeometryChange(for: Double.self) { $0.size.width } action: { newWidth in
            width = newWidth
            host?.updateContext(width: newWidth, dark: colorScheme == .dark)
        }
        .onChange(of: colorScheme) { _, scheme in
            host?.updateContext(width: width, dark: scheme == .dark)
        }
        .onChange(of: host?.status) { _, status in
            if status == .tornDown { onTornDown() }
        }
        .onAppear { if host == nil { restart() } }
        .onDisappear {
            host?.close()
            host = nil
        }
        .sheet(item: Binding(
            get: { host?.pendingAction },
            set: { if $0 == nil, host?.pendingAction != nil { host?.resolveAction(false) } }
        )) { action in
            MCPAppActionApproval(action: action) { approved in
                host?.resolveAction(approved)
            }
        }
    }

    private func restart() {
        host?.close()
        let next = MCPAppHost(resource: resource, environment: environment) { url in
            openURL(url)
        }
        host = next
        next.start(width: width, dark: colorScheme == .dark)
    }
}

private struct MCPAppWebView: UIViewRepresentable {
    let webView: WKWebView

    func makeUIView(context: Context) -> WKWebView { webView }
    func updateUIView(_ uiView: WKWebView, context: Context) {}
}

/// The host-owned approval for an App action. The App cannot act until the
/// user approves; cancelling pauses its further requests.
private struct MCPAppActionApproval: View {
    let action: MCPAppAction
    let resolve: (Bool) -> Void

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text("Review this request. The app cannot act until you approve it.")
                    LabeledContent("Server", value: action.serverName)
                    switch action.kind {
                    case let .tool(name, _):
                        LabeledContent("Tool", value: name)
                    case .message:
                        Text("Sending this message starts a model response in the current conversation. Its selected agent and tools may be used.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
                Section(isTool ? "Arguments" : "Message") {
                    Text(detail)
                        .font(isTool ? .system(.footnote, design: .monospaced) : .body)
                        .textSelection(.enabled)
                }
                Section {
                    Button(isTool ? "Run tool" : "Send message") { resolve(true) }
                } footer: {
                    Text("Cancel pauses further action requests until you close and reopen this app.")
                }
            }
            .navigationTitle(isTool ? "Run tool from app?" : "Send message from app?")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { resolve(false) }
                }
            }
        }
        .interactiveDismissDisabled()
    }

    private var isTool: Bool {
        if case .tool = action.kind { return true }
        return false
    }

    private var detail: String {
        switch action.kind {
        case let .tool(_, argumentsText): argumentsText
        case let .message(text): text
        }
    }
}
