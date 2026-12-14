import LibreChatDomain
import SwiftUI

/// The agent builder's Tools list: add or remove catalog tools, entering the
/// user's own credentials first when a tool needs them. Capabilities, MCP
/// tools and actions already on the agent are kept as they are.
struct AgentToolsEditorView: View {
    let agentID: AgentID
    let agentName: String
    let repository: LibreChatRepository
    let onUnauthorized: @MainActor () async -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var catalog: [AgentToolPlugin] = []
    @State private var original: AgentToolSelection?
    @State private var selection = AgentToolSelection(tools: [])
    @State private var loadError: String?
    @State private var saveError: String?
    @State private var isSaving = false
    @State private var credentialTarget: AgentToolPlugin?
    @State private var searchText = ""

    private var added: [AgentToolPlugin] { catalog.filter { selection.contains($0.key) } }

    private var available: [AgentToolPlugin] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        return catalog.filter { plugin in
            !selection.contains(plugin.key) && (query.isEmpty
                || plugin.name.localizedCaseInsensitiveContains(query)
                || plugin.detail?.localizedCaseInsensitiveContains(query) == true)
        }
    }

    private var hasChanges: Bool { original.map { $0 != selection } ?? false }

    var body: some View {
        NavigationStack {
            content
                .navigationTitle("Tools")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") { dismiss() }
                            .disabled(isSaving)
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        if isSaving {
                            ProgressView()
                        } else {
                            Button("Save") { Task { await save() } }
                                .disabled(!hasChanges)
                        }
                    }
                }
                .sheet(item: $credentialTarget) { plugin in
                    AgentToolCredentialsView(plugin: plugin, repository: repository, onUnauthorized: onUnauthorized) {
                        selection.add(plugin.key)
                    }
                }
        }
        .interactiveDismissDisabled(hasChanges || isSaving)
        .task { await load() }
    }

    @ViewBuilder private var content: some View {
        if original == nil {
            if let loadError {
                ContentUnavailableView {
                    Label("Tools unavailable", systemImage: "wrench.and.screwdriver")
                } description: {
                    Text(loadError)
                } actions: {
                    Button("Retry") { Task { await load() } }
                }
            } else {
                ProgressView("Loading tools…")
            }
        } else {
            List {
                if let saveError {
                    Section {
                        Label(saveError, systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.red)
                    }
                }
                Section {
                    if added.isEmpty {
                        Text("No tools added to \(agentName).")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(added) { plugin in
                        row(plugin, isAdded: true)
                    }
                } header: {
                    Text("Added")
                } footer: {
                    Text("Code, search, MCP servers and actions on this agent are kept as they are.")
                }
                Section("Available") {
                    if available.isEmpty {
                        Text(searchText.isEmpty ? "Every tool is already added." : "No tools match your search.")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(available) { plugin in
                        row(plugin, isAdded: false)
                    }
                }
            }
            .searchable(text: $searchText, prompt: "Search tools")
            .disabled(isSaving)
        }
    }

    private func row(_ plugin: AgentToolPlugin, isAdded: Bool) -> some View {
        HStack(spacing: 12) {
            AsyncImage(url: plugin.iconURL) { image in
                image.resizable().scaledToFit()
            } placeholder: {
                Image(systemName: "wrench.and.screwdriver")
                    .foregroundStyle(.secondary)
            }
            .frame(width: 28, height: 28)
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(plugin.name)
                if let detail = plugin.detail, !detail.isEmpty {
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                if plugin.needsSetup {
                    Text(isAdded ? "Uses your credentials" : "Needs your credentials")
                        .font(.caption2)
                        .foregroundStyle(.orange)
                }
            }
            Spacer(minLength: 8)
            if isAdded {
                Menu {
                    if plugin.needsSetup {
                        Button("Update credentials", systemImage: "key") { credentialTarget = plugin }
                    }
                    Button("Remove", systemImage: "minus.circle", role: .destructive) {
                        selection.remove(plugin.key)
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .imageScale(.large)
                }
                .accessibilityLabel("Options for \(plugin.name)")
            } else {
                Button("Add") {
                    if plugin.needsSetup {
                        credentialTarget = plugin
                    } else {
                        selection.add(plugin.key)
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .accessibilityLabel("Add \(plugin.name)")
            }
        }
    }

    private func load() async {
        loadError = nil
        do {
            async let catalogTask = repository.agentToolCatalog()
            async let toolsTask = repository.agentTools(id: agentID)
            let (plugins, tools) = try await (catalogTask, toolsTask)
            catalog = plugins
            original = tools
            selection = tools
        } catch {
            if error.isUnauthorized { await onUnauthorized() }
            loadError = error.userFacingMessage
        }
    }

    private func save() async {
        guard hasChanges, !isSaving else { return }
        isSaving = true
        saveError = nil
        defer { isSaving = false }
        do {
            let saved = try await repository.updateAgentTools(id: agentID, tools: selection.tools)
            original = saved
            selection = saved
            dismiss()
        } catch {
            if error.isUnauthorized { await onUnauthorized() }
            saveError = error.userFacingMessage
        }
    }
}

/// The tool's declared credential fields, saved to the user's account.
private struct AgentToolCredentialsView: View {
    let plugin: AgentToolPlugin
    let repository: LibreChatRepository
    let onUnauthorized: @MainActor () async -> Void
    let onSaved: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var values: [String: String] = [:]
    @State private var isSaving = false
    @State private var error: String?

    private var canSave: Bool {
        plugin.authFields.allSatisfy { field in
            field.isOptional || !(values[field.key] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                if let detail = plugin.detail, !detail.isEmpty {
                    Section { Text(detail).foregroundStyle(.secondary) }
                }
                Section {
                    ForEach(plugin.authFields) { field in
                        VStack(alignment: .leading, spacing: 4) {
                            SecureField(field.isOptional ? "\(field.label) (optional)" : field.label, text: binding(field.key))
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                            if let detail = field.detail, !detail.isEmpty {
                                Text(detail)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                } footer: {
                    Text("Saved to your account and used whenever this tool runs for you.")
                }
                if let error {
                    Section {
                        Label(error, systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.red)
                    }
                }
            }
            .navigationTitle(plugin.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                        .disabled(isSaving)
                }
                ToolbarItem(placement: .confirmationAction) {
                    if isSaving {
                        ProgressView()
                    } else {
                        Button("Save") { Task { await save() } }
                            .disabled(!canSave)
                    }
                }
            }
        }
        .interactiveDismissDisabled(isSaving)
    }

    private func binding(_ key: String) -> Binding<String> {
        Binding(get: { values[key] ?? "" }, set: { values[key] = $0 })
    }

    private func save() async {
        guard canSave, !isSaving else { return }
        isSaving = true
        error = nil
        defer { isSaving = false }
        // The web form sends every declared field, empty optional ones included.
        var auth: [String: String] = [:]
        for field in plugin.authFields {
            auth[field.key] = (values[field.key] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        }
        do {
            try await repository.saveAgentToolCredentials(pluginKey: plugin.key, values: auth)
            onSaved()
            dismiss()
        } catch {
            if error.isUnauthorized { await onUnauthorized() }
            self.error = error.userFacingMessage
        }
    }
}
