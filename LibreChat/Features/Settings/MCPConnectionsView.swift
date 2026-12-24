import LibreChatDomain
import LibreChatProtocol
import Observation
import SwiftUI

@MainActor
@Observable
final class MCPConnectionsModel {
    enum State: Equatable {
        case idle
        case loading
        case loaded
        case offline
        case forbidden
        case unauthorized
        case failed(String)
    }

    let repository: any MCPRepository
    let isOffline: @MainActor () -> Bool
    let permissions: @MainActor () -> MCPPermissions?
    private let onUnauthorized: @MainActor () async -> Void

    private(set) var state: State = .idle
    private(set) var catalog: MCPConnectionCatalog?
    var query = ""

    init(
        repository: any MCPRepository,
        isOffline: @escaping @MainActor () -> Bool,
        permissions: @escaping @MainActor () -> MCPPermissions? = { nil },
        onUnauthorized: @escaping @MainActor () async -> Void
    ) {
        self.repository = repository
        self.isOffline = isOffline
        self.permissions = permissions
        self.onUnauthorized = onUnauthorized
    }

    var visibleConnections: [MCPConnection] {
        let normalized = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.isEmpty else { return catalog?.connections ?? [] }
        return (catalog?.connections ?? []).filter {
            $0.title.localizedCaseInsensitiveContains(normalized)
                || $0.description?.localizedCaseInsensitiveContains(normalized) == true
        }
    }

    func loadIfNeeded() async {
        guard state == .idle else { return }
        await reload()
    }

    /// The web's `canCreateEditMCPs`: the role's MCP create permission.
    var canCreateServers: Bool {
        permissions()?.create == true
    }

    /// The form edits HTTP and SSE servers only, as the web's does; another
    /// transport would be rewritten on save.
    func canEdit(_ connection: MCPConnection) -> Bool {
        guard canCreateServers, connection.canEdit else { return false }
        switch connection.transport {
        case .streamableHTTP, .serverSentEvents: return true
        default: return false
        }
    }

    /// The server checks DELETE on its own, so it is offered on its own.
    func canDelete(_ connection: MCPConnection) -> Bool {
        canCreateServers && connection.canDelete
    }

    func connection(named name: MCPServerName) -> MCPConnection? {
        catalog?.connections.first { $0.name == name }
    }

    func handleUnauthorized() async {
        state = .unauthorized
        await onUnauthorized()
    }

    /// The message to show for a failed action, or nil once an expired
    /// session has been handed to the app.
    func message(for error: Error) async -> String? {
        if error.isUnauthorized {
            state = .unauthorized
            await onUnauthorized()
            return nil
        }
        return error.userFacingMessage
    }

    func reload() async {
        guard !isOffline() else {
            catalog = nil
            state = .offline
            return
        }
        if catalog == nil { state = .loading }
        do {
            catalog = try await repository.mcpConnections()
            state = .loaded
        } catch is CancellationError {
            return
        } catch {
            catalog = nil
            if error.isUnauthorized {
                state = .unauthorized
                await onUnauthorized()
            } else if case LibreChatProtocolError.httpStatus(403, _, _) = error {
                state = .forbidden
            } else {
                state = .failed(error.userFacingMessage)
            }
        }
    }
}

struct MCPConnectionsView: View {
    @State private var model: MCPConnectionsModel
    @State private var isAddingServer = false

    init(appModel: AppModel, repository: any MCPRepository) {
        _model = State(initialValue: MCPConnectionsModel(
            repository: repository,
            isOffline: { appModel.isOffline },
            permissions: { appModel.mcpPermissions },
            onUnauthorized: appModel.expireSessionCallback()
        ))
    }

    var body: some View {
        List {
            content
        }
        .navigationTitle("MCP Connections")
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $model.query, prompt: "Search MCP connections")
        .refreshable { await model.reload() }
        .task { await model.loadIfNeeded() }
        .toolbar {
            if model.canCreateServers, model.state == .loaded {
                ToolbarItem(placement: .primaryAction) {
                    Button("Add MCP Server", systemImage: "plus") { isAddingServer = true }
                        .disabled(model.isOffline())
                        .accessibilityIdentifier("mcp-add-server")
                }
            }
        }
        .sheet(isPresented: $isAddingServer) {
            MCPServerFormSheet(model: model, serverName: nil)
        }
        .accessibilityIdentifier("mcp-connections")
    }

    @ViewBuilder
    private var content: some View {
        switch model.state {
        case .idle, .loading:
            SkeletonListView(count: 5, horizontalPadding: 0, accessibilityLabel: "Loading connections…")
                .listRowSeparator(.hidden)
        case .offline:
            ContentUnavailableView(
                "Connections need a network",
                systemImage: "wifi.slash",
                description: Text("Connection details and status are not stored for offline browsing.")
            )
            .listRowSeparator(.hidden)
        case .forbidden:
            ContentUnavailableView(
                "Connections unavailable",
                systemImage: "lock.shield",
                description: Text("Your current LibreChat role does not allow using MCP connections.")
            )
            .listRowSeparator(.hidden)
        case .unauthorized:
            ContentUnavailableView(
                "Session expired",
                systemImage: "person.crop.circle.badge.exclamationmark",
                description: Text("Sign in again to view connections.")
            )
            .listRowSeparator(.hidden)
        case let .failed(message):
            ContentUnavailableView {
                Label("Connections unavailable", systemImage: "point.3.connected.trianglepath.dotted")
            } description: {
                Text(message)
            } actions: {
                Button("Try again") { Task { await model.reload() } }
            }
            .listRowSeparator(.hidden)
        case .loaded:
            loadedContent
        }
    }

    @ViewBuilder
    private var loadedContent: some View {
        if model.visibleConnections.isEmpty {
            ContentUnavailableView(
                model.query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    ? "No connections available"
                    : "No matching connections",
                systemImage: "point.3.connected.trianglepath.dotted",
                description: Text(
                    model.query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        ? "This account does not currently have access to an MCP server."
                        : "Try a different name or description."
                )
            )
            .listRowSeparator(.hidden)
        } else {
            Section {
                ForEach(model.visibleConnections) { connection in
                    NavigationLink {
                        MCPConnectionDetailView(model: model, fallback: connection)
                    } label: {
                        MCPConnectionRow(connection: connection)
                    }
                }
            } header: {
                Text("Available to this account")
            } footer: {
                Text("LibreChat owns connection setup, credentials, and tool execution.")
            }
        }
    }
}

private struct MCPConnectionRow: View {
    let connection: MCPConnection

    var body: some View {
        HStack(spacing: 12) {
            // The MCP's identity leads the row — a rounded app-icon-style
            // tile carrying the server's initial. The connection state never
            // replaces the identity mark; it only tints the small trailing
            // dot.
            MCPConnectionIcon(title: connection.title)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 4) {
                Text(connection.title)
                    .font(.body.weight(.semibold))
                    .lineLimit(2)
                Text(connection.connectionState.displayName)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                if connection.requiresOAuth {
                    Text(connection.authorizationState.displayName)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Spacer(minLength: 0)

            // Secondary status dot, mirroring the list's quiet state language.
            Circle()
                .fill(statusColor)
                .frame(width: 9, height: 9)
                .accessibilityLabel(connection.connectionState.displayName)
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(connection.title)
        .accessibilityValue(accessibilityValue)
        .accessibilityHint("Opens connection details.")
    }

    private var accessibilityValue: String {
        var values = [connection.connectionState.displayName]
        if connection.requiresOAuth { values.append(connection.authorizationState.displayName) }
        if connection.isAgentOnly { values.append("Available through agents only") }
        return values.joined(separator: ", ")
    }

    private var statusColor: Color {
        switch connection.connectionState {
        case .connected: .green
        case .connecting: .orange
        case .error: .red
        case .disconnected, .unknown: .secondary
        }
    }
}

/// App-icon-style identity tile for an MCP server: rounded, strongly tinted,
/// seeded by the server title. LibreChat does not ship per-server logos, so
/// this deterministic monogram is the identity — never the connection-state
/// symbol.
struct MCPConnectionIcon: View {
    let title: String

    private var initial: String {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let first = trimmed.first else { return "?" }
        return String(first).uppercased()
    }

    var body: some View {
        Text(initial)
            .font(.headline.weight(.semibold))
            .monospaced()
            .foregroundStyle(.primary)
            .frame(width: 36, height: 36)
            .background(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(Color.primary.opacity(0.08))
            )
            .overlay {
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.12), lineWidth: 1)
            }
    }
}

private struct MCPConnectionDetailView: View {
    let model: MCPConnectionsModel
    let fallback: MCPConnection

    @State private var isWorking = false
    @State private var notice: String?
    @State private var authorization: AuthorizationRequest?
    @State private var isEditingVariables = false
    @State private var isConfirmingRevoke = false
    @State private var isEditingServer = false
    @State private var isConfirmingDelete = false
    @State private var canShare = false
    @State private var isSharing = false
    @Environment(\.dismiss) private var dismiss

    private struct AuthorizationRequest: Identifiable {
        let id = UUID()
        let url: URL
        let origin: URL
        let cookies: [StoredCookie]
    }

    private var connection: MCPConnection {
        model.connection(named: fallback.name) ?? fallback
    }

    private var canRevoke: Bool {
        connection.requiresOAuth || !connection.customVariables.isEmpty
    }

    var body: some View {
        List {
            Section {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 10) {
                        MCPConnectionIcon(title: connection.title)
                            .accessibilityHidden(true)
                        Text(connection.title)
                            .font(.title2.bold())
                    }
                    if let description = connection.description {
                        Text(description)
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                    }
                    if let contact = connection.supportContact {
                        Text("Contact: \(contact)")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                    }
                }
                .padding(.vertical, 6)
            }

            Section("Status") {
                LabeledContent("Connection", value: connection.connectionState.displayName)
                if connection.requiresOAuth {
                    LabeledContent("Authorization", value: connection.authorizationState.displayName)
                }
                if connection.inspectionFailed {
                    Label(
                        "LibreChat could not inspect this connection's tools.",
                        systemImage: "exclamationmark.triangle.fill"
                    )
                    .foregroundStyle(.orange)
                }
            }

            Section {
                Button {
                    Task { await connect() }
                } label: {
                    HStack {
                        Label(
                            connection.connectionState == .connected ? "Reconnect" : "Connect",
                            systemImage: "bolt.horizontal.circle"
                        )
                        if isWorking {
                            Spacer()
                            ProgressView()
                        }
                    }
                }
                .accessibilityIdentifier("mcp-connect")
                if !connection.customVariables.isEmpty {
                    Button("Variables", systemImage: "key") { isEditingVariables = true }
                        .accessibilityIdentifier("mcp-variables")
                }
                if canRevoke {
                    Button("Revoke access", systemImage: "xmark.shield", role: .destructive) {
                        isConfirmingRevoke = true
                    }
                }
            } footer: {
                if let notice {
                    Text(notice)
                }
            }
            .disabled(isWorking || model.isOffline())

            Section("Configuration") {
                if model.canEdit(connection) {
                    Button("Edit MCP Server", systemImage: "pencil") { isEditingServer = true }
                        .disabled(model.isOffline())
                        .accessibilityIdentifier("mcp-edit-server")
                }
                if canShare {
                    Button("Share", systemImage: "person.2") { isSharing = true }
                        .disabled(model.isOffline())
                }
                if model.canDelete(connection) {
                    Button("Delete MCP Server", systemImage: "trash", role: .destructive) {
                        isConfirmingDelete = true
                    }
                    .disabled(isWorking || model.isOffline())
                }
                LabeledContent("Transport", value: connection.transport.displayName)
                LabeledContent("Managed by", value: connection.source.displayName)
                LabeledContent(
                    "Availability",
                    value: connection.isAgentOnly ? "Agents only" : "Chat and agents"
                )
            }
        }
        .navigationTitle(connection.title)
        .navigationBarTitleDisplayMode(.inline)
        .accessibilityIdentifier("mcp-connection-detail")
        .sheet(item: $authorization) { request in
            MCPAuthorizationSheet(
                serverTitle: connection.title,
                authorizationURL: request.url,
                origin: request.origin,
                cookies: request.cookies
            ) { result in
                Task { await finishAuthorization(result) }
            }
        }
        .confirmationDialog(
            "Delete MCP Server?",
            isPresented: $isConfirmingDelete,
            titleVisibility: .visible
        ) {
            Button("Delete", role: .destructive) { Task { await deleteServer() } }
        } message: {
            Text("Are you sure you want to delete this MCP server?")
        }
        .task(id: connection.resourceID) {
            guard let id = connection.resourceID,
                  let repository = model.repository as? LibreChatRepository else { return }
            canShare = await repository.canShareResource(.mcpServer, id: id)
        }
        .sheet(isPresented: $isSharing) {
            if let id = connection.resourceID, let repository = model.repository as? LibreChatRepository {
                ResourceShareView(
                    resourceType: .mcpServer,
                    resourceID: id,
                    resourceName: connection.title,
                    repository: repository,
                    onUnauthorized: { await model.handleUnauthorized() }
                )
            }
        }
        .sheet(isPresented: $isEditingServer) {
            MCPServerFormSheet(model: model, serverName: connection.name)
        }
        .sheet(isPresented: $isEditingVariables) {
            MCPVariablesSheet(connection: connection, model: model) {
                Task { await connect() }
            }
        }
        .confirmationDialog(
            "Revoke access to \(connection.title)?",
            isPresented: $isConfirmingRevoke,
            titleVisibility: .visible
        ) {
            Button("Revoke", role: .destructive) { Task { await revoke() } }
        } message: {
            Text("Your saved variables and sign-in for this server are removed. You can connect again later.")
        }
    }

    private func connect() async {
        isWorking = true
        defer { isWorking = false }
        notice = nil
        do {
            await present(try await model.repository.connectMCP(connection.name), afterAuthorization: false)
        } catch {
            notice = await model.message(for: error)
        }
    }

    private func present(_ outcome: MCPConnectOutcome, afterAuthorization: Bool) async {
        switch outcome {
        case .connected:
            notice = "Connected."
        case .deferred:
            notice = "This server connects the next time a chat uses it."
        case let .authorize(url):
            guard !afterAuthorization,
                  let source = model.repository as? any MCPAuthorizationCookieSource else {
                notice = "Sign-in did not finish. Try connecting again."
                break
            }
            authorization = AuthorizationRequest(
                url: url,
                origin: await source.mcpAuthorizationOrigin,
                cookies: await source.mcpAuthorizationCookies()
            )
            return
        case let .failed(message):
            notice = message
        }
        await model.reload()
    }

    private func finishAuthorization(_ result: MCPAuthorizationResult?) async {
        isWorking = true
        defer { isWorking = false }
        do {
            switch result {
            case nil:
                try await model.repository.cancelMCPAuthorization(connection.name)
                notice = "Sign-in was cancelled."
                await model.reload()
            case let .failed(message):
                notice = message
                await model.reload()
            case .succeeded:
                // As on the web, a finished sign-in is followed by a reinitialize
                // that picks up the new tokens.
                await present(try await model.repository.connectMCP(connection.name), afterAuthorization: true)
            }
        } catch {
            notice = await model.message(for: error)
        }
    }

    private func deleteServer() async {
        isWorking = true
        defer { isWorking = false }
        do {
            try await model.repository.deleteMCPServer(connection.name)
            await model.reload()
            dismiss()
        } catch {
            if let mapped = LibreChatMCPServerForm.errorMessage(error) {
                notice = mapped
            } else {
                notice = await model.message(for: error)
            }
        }
    }

    private func revoke() async {
        isWorking = true
        defer { isWorking = false }
        do {
            try await model.repository.revokeMCP(connection.name)
            notice = "Access revoked."
            await model.reload()
        } catch {
            notice = await model.message(for: error)
        }
    }
}

/// The web's custom-variables dialog: each field shows whether a value is
/// stored; a blank field keeps it.
private struct MCPVariablesSheet: View {
    let connection: MCPConnection
    let model: MCPConnectionsModel
    let onSaved: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var values: [String: String] = [:]
    @State private var flags: [String: Bool] = [:]
    @State private var isSaving = false
    @State private var error: String?

    var body: some View {
        NavigationStack {
            Form {
                ForEach(connection.customVariables) { variable in
                    Section {
                        let binding = Binding(
                            get: { values[variable.key, default: ""] },
                            set: { values[variable.key] = $0 }
                        )
                        let prompt = flags[variable.key] == true ? "Saved, enter to replace" : "Not set"
                        Group {
                            if variable.isSensitive {
                                SecureField(variable.title, text: binding, prompt: Text(prompt))
                            } else {
                                TextField(variable.title, text: binding, prompt: Text(prompt))
                            }
                        }
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    } header: {
                        Text(variable.isOptional == true ? "\(variable.title) (optional)" : variable.title)
                    } footer: {
                        if !variable.description.isEmpty {
                            Text(variable.description)
                        }
                    }
                }
                if let error {
                    Text(error).foregroundStyle(.red)
                }
            }
            .navigationTitle("Variables")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { Task { await save() } }
                        .disabled(isSaving || values.values.allSatisfy(\.isEmpty))
                }
            }
            .task {
                do {
                    let saved = try await model.repository.mcpSavedVariables(connection.name)
                    flags = saved.flags
                    for variable in connection.customVariables where !variable.isSensitive {
                        // Anything typed while this loaded wins.
                        if values[variable.key, default: ""].isEmpty {
                            values[variable.key] = saved.values[variable.key]
                        }
                    }
                } catch {
                    if await model.message(for: error) == nil { dismiss() }
                }
            }
        }
    }

    private func save() async {
        isSaving = true
        defer { isSaving = false }
        do {
            try await model.repository.saveMCPVariables(connection.name, values: values)
            dismiss()
            onSaved()
        } catch {
            guard let message = await model.message(for: error) else {
                dismiss()
                return
            }
            self.error = message
        }
    }
}
