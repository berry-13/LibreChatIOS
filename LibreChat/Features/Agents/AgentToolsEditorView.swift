import LibreChatDomain
import LibreChatProtocol
import SwiftUI

/// The agent builder's Tools list: built-in capabilities and catalog tools,
/// entering the user's own credentials first when a tool needs them, and the
/// agent's OpenAPI actions. MCP tools already on the agent are kept as they are.
struct AgentToolsEditorView: View {
    let agentID: AgentID
    let agentName: String
    let repository: LibreChatRepository
    let onUnauthorized: @MainActor () async -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var catalog: [AgentToolPlugin] = []
    @State private var capabilities: [AgentCapability] = []
    @State private var favorites: Set<ToolFavorite> = []
    @State private var favoriteError: String?
    /// One request per star at a time, so a fast second tap cannot race it.
    @State private var pendingFavorites: Set<ToolFavorite> = []
    @State private var original: AgentToolSelection?
    @State private var selection = AgentToolSelection(tools: [])
    @State private var loadError: String?
    @State private var saveError: String?
    @State private var isSaving = false
    @State private var credentialTarget: AgentToolPlugin?
    @State private var searchText = ""
    @State private var actions: [AgentAction] = []
    @State private var actionsEnabled = false
    @State private var actionTarget: ActionTarget?
    /// Set when an action change could not be read back: saving the list
    /// then could resend tools the server already removed.
    @State private var toolsOutOfDate = false

    private var added: [AgentToolPlugin] { catalog.filter { selection.contains($0.key) } }

    private var unadded: [AgentToolPlugin] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        return catalog.filter { plugin in
            !selection.contains(plugin.key) && (query.isEmpty
                || plugin.name.localizedCaseInsensitiveContains(query)
                || plugin.detail?.localizedCaseInsensitiveContains(query) == true)
        }
    }

    private var favoriteAvailable: [AgentToolPlugin] { unadded.filter { isFavorite(.tool, $0.key) } }
    private var available: [AgentToolPlugin] { unadded.filter { !isFavorite(.tool, $0.key) } }

    private func isFavorite(_ kind: ToolFavorite.Kind, _ id: String) -> Bool {
        favorites.contains(ToolFavorite(kind: kind, itemID: id))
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
                                .disabled(!hasChanges || toolsOutOfDate)
                        }
                    }
                }
                .sheet(item: $actionTarget) { target in
                    AgentActionEditorView(
                        agentID: agentID,
                        action: target.action,
                        repository: repository,
                        onUnauthorized: onUnauthorized
                    ) { serverTools in
                        Task { await actionsChanged(serverTools) }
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
                if let favoriteError {
                    Section {
                        Label(favoriteError, systemImage: "star.slash")
                            .foregroundStyle(.red)
                    }
                }
                if let saveError {
                    Section {
                        Label(saveError, systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.red)
                    }
                }
                if !capabilities.isEmpty {
                    Section("Capabilities") {
                        ForEach(capabilities) { capability in
                            capabilityRow(capability)
                        }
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
                    Text("MCP servers on this agent are kept as they are.")
                }
                if actionsEnabled || !actions.isEmpty {
                    Section("Actions") {
                        ForEach(actions) { action in
                            Button { actionTarget = ActionTarget(action: action) } label: {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(action.name)
                                        .foregroundStyle(.primary)
                                    Text(action.endpointCount == 1 ? "1 endpoint" : "\(action.endpointCount) endpoints")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                        if actionsEnabled {
                            Button("Add Action", systemImage: "plus") { actionTarget = ActionTarget(action: nil) }
                        }
                    }
                }
                if !favoriteAvailable.isEmpty {
                    Section("Favorites") {
                        ForEach(favoriteAvailable) { plugin in
                            row(plugin, isAdded: false)
                        }
                    }
                }
                Section("Available") {
                    if available.isEmpty, favoriteAvailable.isEmpty {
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

    private func capabilityRow(_ capability: AgentCapability) -> some View {
        let isOn = selection.isEnabled(capability)
        let locked = isOn && !selection.canDisable(capability)
        return HStack(spacing: 8) {
            favoriteButton(.builtin, capability.rawValue, name: capability.title)
            Toggle(isOn: Binding(
                get: { selection.isEnabled(capability) },
                set: { selection.set(capability, enabled: $0) }
            )) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(capability.title)
                    Text(locked ? "Remove this agent's files on the web to turn it off." : capability.subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .disabled(locked)
        }
    }

    private func favoriteButton(_ kind: ToolFavorite.Kind, _ id: String, name: String) -> some View {
        let starred = isFavorite(kind, id)
        return Button {
            Task { await toggleFavorite(ToolFavorite(kind: kind, itemID: id)) }
        } label: {
            Image(systemName: starred ? "star.fill" : "star")
                .foregroundStyle(starred ? Color.yellow : Color.secondary)
        }
        .buttonStyle(.borderless)
        .disabled(pendingFavorites.contains(ToolFavorite(kind: kind, itemID: id)))
        .accessibilityLabel(starred ? "Remove \(name) from favorites" : "Add \(name) to favorites")
    }

    private func toggleFavorite(_ favorite: ToolFavorite) async {
        guard pendingFavorites.insert(favorite).inserted else { return }
        defer { pendingFavorites.remove(favorite) }
        let isOn = !favorites.contains(favorite)
        favoriteError = nil
        // Optimistic, as the web's star; a refused change is put back.
        if isOn { favorites.insert(favorite) } else { favorites.remove(favorite) }
        do {
            try await repository.setToolFavorite(favorite, isFavorite: isOn)
        } catch {
            if isOn { favorites.remove(favorite) } else { favorites.insert(favorite) }
            if error.isUnauthorized { await onUnauthorized() }
            favoriteError = error.userFacingMessage
        }
    }

    private func row(_ plugin: AgentToolPlugin, isAdded: Bool) -> some View {
        HStack(spacing: 12) {
            favoriteButton(.tool, plugin.key, name: plugin.name)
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
            async let capabilitiesTask = repository.availableAgentCapabilities()
            let (plugins, tools, allowed) = try await (catalogTask, toolsTask, capabilitiesTask)
            catalog = plugins
            capabilities = allowed
            // Favorites only order the list; the editor works without them.
            favorites = (try? await repository.toolFavorites()) ?? []
            // Actions are edited on their own; the tools list works without them.
            actions = (try? await repository.agentActions(agentID: agentID)) ?? []
            actionsEnabled = (try? await repository.agentActionsEnabled()) ?? false
            original = tools
            selection = tools
        } catch {
            if error.isUnauthorized { await onUnauthorized() }
            loadError = error.userFacingMessage
        }
    }

    /// An action save or delete is already on the server: keep the unsaved
    /// choices for other tools and take the server's action tools.
    private func actionsChanged(_ serverTools: [String]?) async {
        var serverTools = serverTools
        if serverTools == nil {
            serverTools = try? await repository.agentTools(id: agentID).tools
        }
        if serverTools == nil {
            toolsOutOfDate = true
            saveError = "This agent's tools could not be refreshed. Close Tools and open it again before saving."
        }
        if let serverTools {
            original = original?.rebasingActions(onto: serverTools)
            selection = selection.rebasingActions(onto: serverTools)
        }
        if let refreshed = try? await repository.agentActions(agentID: agentID) {
            actions = refreshed
        }
    }

    private func save() async {
        guard hasChanges, !toolsOutOfDate, !isSaving else { return }
        isSaving = true
        saveError = nil
        defer { isSaving = false }
        do {
            let saved = try await repository.updateAgentTools(id: agentID, selection: selection)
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

private extension AgentCapability {
    var title: String {
        switch self {
        case .executeCode: "Run code"
        case .webSearch: "Web search"
        case .artifacts: "Artifacts"
        case .fileSearch: "File search"
        }
    }

    var subtitle: String {
        switch self {
        case .executeCode: "Lets the agent write and run code."
        case .webSearch: "Lets the agent search the web for current information."
        case .artifacts: "Lets the agent create interactive previews."
        case .fileSearch: "Lets the agent search the files you give it."
        }
    }
}

private struct ActionTarget: Identifiable {
    let action: AgentAction?
    var id: String { action?.id ?? "new" }
}
