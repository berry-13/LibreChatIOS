import LibreChatDomain
import LibreChatProtocol
import SwiftUI
import UIKit

/// The web's Add / Edit MCP Server dialog. Secrets are never read back: on
/// edit a blank key or client secret keeps the stored one.
struct MCPServerFormSheet: View {
    let model: MCPConnectionsModel
    /// Nil creates a server.
    let serverName: MCPServerName?
    var onDeleted: () -> Void = {}

    @Environment(\.dismiss) private var dismiss
    @State private var draft = MCPServerDraft()
    @State private var original = MCPServerDraft()
    @State private var trusted = false
    @State private var isLoading = false
    @State private var loadFailed = false
    @State private var isSaving = false
    @State private var isConfirmingDelete = false
    @State private var error: String?
    @State private var createdServer: MCPServerName?
    @State private var origin: URL?
    @State private var hasLoaded = false

    private var isEditing: Bool { serverName != nil }

    private var connection: MCPConnection? {
        serverName.flatMap(model.connection(named:))
    }

    private var canConfigureOBO: Bool {
        model.permissions()?.configureOnBehalfOf == true
    }

    /// As on the web, OBO stays visible but locked when the role lost the
    /// permission after the server was set up with it.
    private var isOBOLocked: Bool {
        original.authKind == .onBehalfOf && !canConfigureOBO
    }

    private var authKinds: [MCPServerDraft.AuthKind] {
        canConfigureOBO || original.authKind == .onBehalfOf
            ? MCPServerDraft.AuthKind.allCases
            : [.none, .apiKey, .oauth]
    }

    private var canSave: Bool {
        !isSaving && !isLoading && !loadFailed && trusted
            && draft.isTitleValid && draft.isURLValid
            && (draft.authKind != .onBehalfOf || isOBOLocked
                || !draft.oboScopes.trimmingCharacters(in: .whitespaces).isEmpty)
            && (!isEditing || draft != original)
    }

    var body: some View {
        NavigationStack {
            Form {
                if let createdServer {
                    redirectSection(for: createdServer)
                } else {
                    fields
                }
            }
            .navigationTitle(createdServer != nil ? "MCP server created" : isEditing ? "Edit MCP Server" : "Add MCP Server")
            .navigationBarTitleDisplayMode(.inline)
            .interactiveDismissDisabled(isSaving || (isEditing ? draft != original : draft != MCPServerDraft()))
            .toolbar { toolbar }
            .confirmationDialog(
                "Delete MCP Server?",
                isPresented: $isConfirmingDelete,
                titleVisibility: .visible
            ) {
                Button("Delete", role: .destructive) { Task { await delete() } }
            } message: {
                Text("Are you sure you want to delete this MCP server?")
            }
            .task { await load() }
        }
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        if createdServer != nil {
            ToolbarItem(placement: .confirmationAction) {
                Button("Done") { dismiss() }
            }
        } else {
            ToolbarItem(placement: .cancellationAction) {
                Button("Cancel") { dismiss() }
                    .disabled(isSaving)
            }
            ToolbarItem(placement: .confirmationAction) {
                if isSaving {
                    ProgressView()
                } else {
                    Button(isEditing ? "Save" : "Create") { Task { await save() } }
                        .disabled(!canSave)
                        .accessibilityIdentifier("mcp-server-save")
                }
            }
        }
    }

    @ViewBuilder
    private var fields: some View {
        if isLoading {
            ProgressView()
                .frame(maxWidth: .infinity)
        } else if loadFailed {
            ContentUnavailableView {
                Label("Server unavailable", systemImage: "exclamationmark.triangle")
            } description: {
                Text(error ?? "This server's settings could not be loaded.")
            } actions: {
                Button("Try again") { Task { await load(force: true) } }
            }
        } else {
            if let serverName {
                Section {
                    LabeledContent("Unique Server Identifier", value: serverName.rawValue)
                        .textSelection(.enabled)
                }
            }

            Section {
                TextField("Name", text: $draft.title)
                    .accessibilityIdentifier("mcp-server-title")
                TextField("Description (optional)", text: $draft.description, axis: .vertical)
                    .lineLimit(1...4)
            } footer: {
                if !draft.title.isEmpty, !draft.isTitleValid {
                    Text("Title must start with a letter or number and can include spaces, hyphens, and apostrophes")
                        .foregroundStyle(.red)
                }
            }

            Section {
                TextField("https://mcp.example.com", text: $draft.url)
                    .keyboardType(.URL)
                    .textContentType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .disabled(isOBOLocked)
                    .accessibilityIdentifier("mcp-server-url")
                Picker("Transport", selection: $draft.transport) {
                    Text("Streamable HTTPS").tag(MCPServerDraft.Transport.streamableHTTP)
                    Text("SSE").tag(MCPServerDraft.Transport.serverSentEvents)
                }
                .disabled(isOBOLocked)
            } header: {
                Text("MCP Server URL")
            } footer: {
                if !draft.url.isEmpty, !draft.isURLValid {
                    Text("Please enter a valid URL").foregroundStyle(.red)
                }
            }

            authSection

            if !isEditing {
                Section {
                    Toggle("I trust this application", isOn: $trusted)
                        .accessibilityIdentifier("mcp-server-trust")
                } footer: {
                    Text("Custom connectors are not verified by LibreChat")
                }
            }

            if let error {
                Section {
                    Text(error).foregroundStyle(.red)
                }
            }

            if isEditing, connection?.canDelete == true {
                Section {
                    Button("Delete MCP Server", role: .destructive) { isConfirmingDelete = true }
                        .disabled(isSaving)
                }
            }
        }
    }

    @ViewBuilder
    private var authSection: some View {
        Section {
            Picker("Authentication", selection: $draft.authKind) {
                ForEach(authKinds, id: \.self) { kind in
                    Text(label(for: kind)).tag(kind)
                }
            }
            .disabled(isOBOLocked)

            switch draft.authKind {
            case .none:
                EmptyView()
            case .apiKey:
                Toggle("Each user provides their own key", isOn: Binding(
                    get: { draft.keySource == .user },
                    set: { draft.keySource = $0 ? .user : .admin }
                ))
                if draft.keySource == .admin {
                    SecureField(
                        "API Key",
                        text: $draft.apiKey,
                        prompt: Text(isEditing ? "Leave blank to keep existing" : "API Key")
                    )
                }
                Picker("Header Format", selection: $draft.keyAuthorization) {
                    Text("Bearer").tag(MCPServerDraft.KeyAuthorization.bearer)
                    Text("Basic").tag(MCPServerDraft.KeyAuthorization.basic)
                    Text("Custom").tag(MCPServerDraft.KeyAuthorization.custom)
                }
                if draft.keyAuthorization == .custom {
                    TextField("Custom Header Name", text: $draft.customHeader)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                }
            case .oauth:
                Group {
                    TextField("Client ID", text: $draft.oauthClientID)
                    SecureField(
                        "Client Secret",
                        text: $draft.oauthClientSecret,
                        prompt: Text(isEditing ? "Leave blank to keep existing" : "Client Secret")
                    )
                    TextField("Authorization URL", text: $draft.oauthAuthorizationURL)
                        .keyboardType(.URL)
                    TextField("Token URL", text: $draft.oauthTokenURL)
                        .keyboardType(.URL)
                    TextField("Scope", text: $draft.oauthScope)
                }
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                Picker("Token Exchange Method", selection: $draft.tokenExchange) {
                    Text("Auto").tag(MCPServerDraft.TokenExchange?.none)
                    Text("Default (POST request)").tag(MCPServerDraft.TokenExchange?.some(.defaultPost))
                    Text("Basic authorization header").tag(MCPServerDraft.TokenExchange?.some(.basicAuthHeader))
                }
                if let serverName, let uri = redirectURI(for: serverName) {
                    LabeledContent("Redirect URI") {
                        Text(uri).textSelection(.enabled)
                    }
                }
            case .onBehalfOf:
                TextField("api://<client-id>/Mcp.Tools.ReadWrite", text: $draft.oboScopes)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .disabled(isOBOLocked)
            }
        } header: {
            Text("Authentication")
        } footer: {
            switch draft.authKind {
            case .onBehalfOf:
                Text(isOBOLocked
                    ? "OBO is configured for this server but your role no longer has permission to modify it. Contact an administrator to make changes."
                    : "Scopes to request for the downstream MCP server via the On-Behalf-Of flow. Requires OpenID Connect authentication (e.g., Entra ID).")
            default:
                Text("How LibreChat identifies itself to the server. Choose None if the server is open.")
            }
        }
    }

    private func redirectSection(for name: MCPServerName) -> some View {
        Section {
            if let uri = redirectURI(for: name) {
                Text(uri).textSelection(.enabled)
                Button("Copy", systemImage: "doc.on.doc") { UIPasteboard.general.string = uri }
            }
        } header: {
            Text("Redirect URI")
        } footer: {
            Text("Copy this redirect URI and configure it in your OAuth provider settings.")
        }
    }

    private func label(for kind: MCPServerDraft.AuthKind) -> String {
        switch kind {
        case .none: "None (Auto-detect)"
        case .apiKey: "API Key"
        case .oauth: "OAuth"
        case .onBehalfOf: "On-Behalf-Of (OBO)"
        }
    }

    private func redirectURI(for name: MCPServerName) -> String? {
        origin?.appending(path: "api/mcp/\(name.rawValue)/oauth/callback").absoluteString
    }

    private func load(force: Bool = false) async {
        if origin == nil, let source = model.repository as? any MCPAuthorizationCookieSource {
            origin = await source.mcpAuthorizationOrigin
        }
        guard let serverName, force || !hasLoaded else { return }
        hasLoaded = true
        isLoading = true
        loadFailed = false
        error = nil
        defer { isLoading = false }
        do {
            let loaded = try await model.repository.mcpServerDraft(serverName)
            draft = loaded
            original = loaded
            trusted = true
        } catch is CancellationError {
            return
        } catch {
            guard let message = await model.message(for: error) else {
                dismiss()
                return
            }
            self.error = message
            loadFailed = true
        }
    }

    private func save() async {
        guard canSave else { return }
        isSaving = true
        error = nil
        defer { isSaving = false }
        do {
            if let serverName {
                try await model.repository.updateMCPServer(serverName, draft: draft)
                await model.reload()
                dismiss()
            } else {
                let name = try await model.repository.createMCPServer(draft)
                await model.reload()
                // The web shows the redirect URI to register after an OAuth create.
                if draft.authKind == .oauth {
                    createdServer = name
                } else {
                    dismiss()
                }
            }
        } catch {
            await show(error)
        }
    }

    private func delete() async {
        guard let serverName else { return }
        isSaving = true
        error = nil
        defer { isSaving = false }
        do {
            try await model.repository.deleteMCPServer(serverName)
            await model.reload()
            dismiss()
            onDeleted()
        } catch {
            await show(error)
        }
    }

    private func show(_ error: Error) async {
        if let mapped = LibreChatMCPServerForm.errorMessage(error) {
            self.error = mapped
        } else if let message = await model.message(for: error) {
            self.error = message
        } else {
            dismiss()
        }
    }
}
