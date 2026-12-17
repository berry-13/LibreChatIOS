import LibreChatDomain
import LibreChatProtocol
import SwiftUI

/// The agent builder's Tools list: built-in capabilities and catalog tools,
/// entering the user's own credentials first when a tool needs them, and the
/// agent's OpenAPI actions. MCP tools already on the agent are kept as they are.
struct AgentToolsEditorView: View {
    let appModel: AppModel
    let agentID: AgentID
    let agentName: String
    let repository: LibreChatRepository
    let onUnauthorized: @MainActor () async -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize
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
    @State private var kind = MarketplaceKind.all
    @State private var scope = MarketplaceScope.all
    @State private var groups: [AgentMCPGroup] = []
    @State private var loadingServers = false
    @State private var serverError: String?
    @State private var showConnections = false
    @State private var showFiles = false
    @State private var collaborationTool: CollaborationTool?
    @State private var collaborationConfig: AgentOrchestrationConfig?
    @State private var originalCollaboration: AgentOrchestration?
    @State private var collaboration = AgentOrchestration()
    @State private var collaborationFailed = false
    @State private var filesOutOfDate = false
    @State private var actions: [AgentAction] = []
    @State private var actionsEnabled = false
    @State private var actionTarget: ActionTarget?
    /// Set when an action change could not be read back: saving the list
    /// then could resend tools the server already removed.
    @State private var toolsOutOfDate = false

    private var added: [AgentToolPlugin] { catalog.filter { selection.contains($0.key) } }

    private func isFavorite(_ kind: ToolFavorite.Kind, _ id: String) -> Bool {
        favorites.contains(ToolFavorite(kind: kind, itemID: id))
    }

    private var hasToolChanges: Bool {
        original.map { $0 != selection || $0.tools != selection.resolvedTools } ?? false
    }

    private var hasChanges: Bool {
        hasToolChanges || (originalCollaboration.map { $0 != collaboration } ?? false)
    }

    @ViewBuilder private var editorContent: some View {
        #if DEBUG
        if let audit = ParityAudit.current, !audit.failed && !audit.loading {
            marketplace
        } else {
            content
        }
        #else
        content
        #endif
    }

    var body: some View {
        NavigationStack {
            editorContent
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
                                .disabled(!hasChanges || toolsOutOfDate || filesOutOfDate)
                        }
                    }
                }
                .sheet(item: $collaborationTool) { tool in
                    if let collaborationConfig {
                        AgentAdvancedEditorView(
                            agentID: agentID, repository: repository, onUnauthorized: onUnauthorized,
                            marketplace: .init(tool: tool, config: collaborationConfig, draft: collaboration) {
                                collaboration = $0
                            }
                        )
                    }
                }
                .sheet(isPresented: $showFiles) {
                    AgentFilesView(agentID: agentID, name: agentName, repository: repository,
                                   onUnauthorized: onUnauthorized) { updated in
                        filesOutOfDate = updated == nil
                        guard let updated else { return }
                        if let previous = original {
                            selection = selection.rebasingFileChanges(from: previous, onto: updated)
                        }
                        original = updated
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
        .sheet(isPresented: $showConnections, onDismiss: { Task { await loadServers() } }) {
            NavigationStack {
                MCPConnectionsView(appModel: appModel, repository: repository)
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Done") { showConnections = false }
                        }
                    }
            }
        }
        .interactiveDismissDisabled(hasChanges || isSaving)
        .task { await load() }
        .task { await loadCollaboration() }
        .task(id: appModel.canBrowseMCPConnections) { await loadServers() }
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
                Section {
                    NavigationLink {
                        marketplace
                    } label: {
                        Label("Tools marketplace", systemImage: "square.grid.2x2")
                    }
                    .accessibilityIdentifier("tools-marketplace")
                    Button("Agent files", systemImage: "folder") { showFiles = true }
                    if filesOutOfDate {
                        Text("Reopen Tools to refresh file changes before saving.")
                            .foregroundStyle(.secondary)
                    }
                } footer: {
                    Text("Browse tools and servers for \(agentName). Save changes here when you’re done.")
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
                }
                if !attachedGroups.isEmpty {
                    Section("MCP servers") {
                        ForEach(attachedGroups) { group in serverRow(group) }
                    }
                }
                actionSection(actions)
            }
            .disabled(isSaving)
        }
    }

    private enum MarketplaceKind: String, CaseIterable {
        case all = "All types", builtin = "Capabilities", plugin = "Tools", mcp = "MCP servers", action = "Actions"
    }

    private enum MarketplaceScope: String, CaseIterable {
        case all = "Browse", added = "Added", favorites = "Favorites"
    }

    private var serverKeys: AgentMCPToolSet {
        AgentMCPToolSet(names: groups.map(\.id), pluginKeys: catalog.map(\.key))
    }

    private var attachedGroups: [AgentMCPGroup] {
        let keys = serverKeys
        return groups.filter { keys.contains($0.id, in: selection) }
    }

    private func matches(_ name: String, _ detail: String? = nil) -> Bool {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        return query.isEmpty || name.localizedCaseInsensitiveContains(query)
            || detail?.localizedCaseInsensitiveContains(query) == true
    }

    private func includes(_ type: MarketplaceKind, _ favorite: ToolFavorite.Kind, _ id: String, added: Bool) -> Bool {
        guard kind == .all || kind == type else { return false }
        switch scope {
        case .all: return true
        case .added: return added
        case .favorites: return isFavorite(favorite, id)
        }
    }

    private var marketplace: some View {
        List {
            Section {
                let filter = Picker("Filter", selection: $scope) {
                    ForEach(MarketplaceScope.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                if typeSize.isAccessibilitySize {
                    filter.pickerStyle(.menu)
                } else {
                    filter.pickerStyle(.segmented)
                }
                Picker("Type", selection: $kind) {
                    ForEach(MarketplaceKind.allCases, id: \.self) { type in
                        if type != .mcp || appModel.canBrowseMCPConnections {
                            Text(type.rawValue).tag(type)
                        }
                    }
                }
            } footer: {
                Text("Tool choices apply when you save \(agentName)’s tools. Favorites and setup changes apply immediately.")
            }
            if let favoriteError {
                Label(favoriteError, systemImage: "star.slash").foregroundStyle(.red)
            }
            marketplaceEntries
            if (kind == .all || kind == .mcp) && appModel.canBrowseMCPConnections {
                Section {
                    if loadingServers { ProgressView("Loading MCP servers") }
                    if let serverError {
                        Text(serverError).foregroundStyle(.secondary)
                        Button("Try again") { Task { await loadServers() } }
                    }
                    Button("Manage MCP connections", systemImage: "network") { showConnections = true }
                }
            }
        }
        .navigationTitle(typeSize.isAccessibilitySize ? "Marketplace" : "Tools marketplace")
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $searchText, prompt: typeSize.isAccessibilitySize ? "Search" : "Search tools and servers")
    }

    @ViewBuilder private var marketplaceEntries: some View {
        let builtins = capabilities.filter {
            includes(.builtin, .builtin, $0.id, added: selection.isEnabled($0)) && matches($0.title, $0.subtitle)
        }
        let plugins = catalog.filter {
            includes(.plugin, .tool, $0.key, added: selection.contains($0.key)) && matches($0.name, $0.detail)
        }
        let keys = serverKeys
        let servers = groups.filter {
            includes(.mcp, .mcp, $0.id, added: keys.contains($0.id, in: selection)) &&
                (matches($0.connection.title, $0.connection.description) || matches($0.id)
                    || $0.tools.contains { matches($0.name, $0.detail) })
        }
        let showActions = (kind == .all || kind == .action) && scope != .favorites
        let results = actions.filter { showActions && matches($0.name) }
        let collaborationItems = CollaborationTool.allCases.filter { tool in
            guard let config = collaborationConfig else { return false }
            return tool.available(config) && matches(tool.title, tool.detail)
                && includes(.builtin, .builtin, tool.id, added: tool.added(collaboration, config: config))
        }
        if kind == .all || kind == .builtin {
            if collaborationFailed {
                Section {
                    Text("Couldn’t load collaboration tools.").foregroundStyle(.secondary)
                    Button("Try again") { Task { await loadCollaboration() } }
                }
            } else if let config = collaborationConfig, !collaborationItems.isEmpty {
                Section("Collaboration") {
                    ForEach(collaborationItems) { tool in
                        HStack(spacing: 8) {
                            favoriteButton(.builtin, tool.id, name: tool.title)
                            Button {
                                collaborationTool = tool
                            } label: {
                                HStack {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(tool.title)
                                        Text(tool.detail).font(.caption).foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    if tool.added(collaboration, config: config) {
                                        Image(systemName: "checkmark.circle.fill")
                                            .foregroundStyle(Color.accentColor)
                                            .accessibilityLabel("Added")
                                    }
                                    Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            } else if collaborationConfig == nil {
                ProgressView("Loading collaboration tools")
            }
        }
        if !builtins.isEmpty {
            Section("Capabilities") { ForEach(builtins) { capabilityRow($0) } }
        }
        if !servers.isEmpty {
            Section("MCP servers") { ForEach(servers) { serverRow($0) } }
        }
        if !plugins.isEmpty {
            Section("Tools") {
                ForEach(plugins) { plugin in row(plugin, isAdded: selection.contains(plugin.key)) }
            }
        }
        if showActions { actionSection(results, offerCreation: scope == .all && searchText.isEmpty) }
        if collaborationItems.isEmpty && builtins.isEmpty && plugins.isEmpty && servers.isEmpty
            && results.isEmpty && !loadingServers && collaborationConfig != nil {
            ContentUnavailableView(
                scope == .favorites ? "No matching favorites" : "No matching tools",
                systemImage: scope == .favorites ? "star" : "magnifyingglass",
                description: Text("Try a different search or filter.")
            )
        }
    }

    @ViewBuilder
    private func actionSection(_ results: [AgentAction], offerCreation: Bool = true) -> some View {
        if (actionsEnabled && offerCreation) || !results.isEmpty {
            Section("Actions") {
                ForEach(results) { action in
                    Button { actionTarget = ActionTarget(action: action) } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(action.name).foregroundStyle(.primary)
                            Text(action.endpointCount == 1 ? "1 endpoint" : "\(action.endpointCount) endpoints")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                if actionsEnabled && offerCreation {
                    Button("Add Action", systemImage: "plus") { actionTarget = ActionTarget(action: nil) }
                }
            }
        }
    }

    private func serverRow(_ group: AgentMCPGroup) -> some View {
        let attached = serverKeys.contains(group.id, in: selection)
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                favoriteButton(.mcp, group.id, name: group.connection.title)
                Text(group.connection.title).font(.headline)
                Spacer()
                if attached || group.ready {
                    Button(attached ? "Remove" : "Add") {
                        serverKeys.set(group.id, tools: group.tools.map(\.key), enabled: !attached, in: &selection)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .accessibilityLabel(attached ? "Remove \(group.connection.title)" : "Add \(group.connection.title)")
                } else {
                    Button("Set up") { showConnections = true }.buttonStyle(.bordered)
                }
            }
            if let description = group.connection.description {
                Text(description).font(.caption).foregroundStyle(.secondary)
            }
            if group.tools.isEmpty {
                Text("Includes all tools available when the agent runs.")
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                DisclosureGroup("Tools (\(group.tools.count))") {
                    ForEach(group.tools) { tool in
                        serverTool(tool, in: group, attached: attached)
                    }
                }
            }
        }
        .disabled(loadingServers)
    }

    @ViewBuilder
    private func serverTool(_ tool: AgentToolPlugin, in group: AgentMCPGroup, attached: Bool) -> some View {
        let label = VStack(alignment: .leading, spacing: 3) {
            Text(tool.name)
            if let detail = tool.detail { Text(detail).font(.caption).foregroundStyle(.secondary) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 4)
        if attached && group.ready {
            Toggle(isOn: Binding(
                get: { serverKeys.includes(tool.key, on: group.id, in: selection) },
                set: { enabled in
                    serverKeys.setTool(tool.key, on: group.id, tools: group.tools.map(\.key), enabled: enabled, in: &selection)
                }
            )) { label }
        } else {
            label
        }
    }

    private func loadCollaboration() async {
        #if DEBUG
        if let audit = ParityAudit.current {
            collaborationConfig = .init(subagentsEnabled: true, graphsEnabled: true)
            collaboration = audit.orchestration
            if audit.empty { scope = .favorites }
            return
        }
        #endif
        guard originalCollaboration == nil else { return }
        collaborationFailed = false
        do {
            async let state = repository.agentOrchestration(id: agentID)
            async let config = repository.agentOrchestrationConfig()
            let (current, allowed) = try await (state, config)
            guard !Task.isCancelled, originalCollaboration == nil else { return }
            originalCollaboration = current
            collaboration = current
            collaborationConfig = allowed
        } catch {
            if Task.isCancelled { return }
            if error.isUnauthorized { await onUnauthorized() }
            collaborationFailed = true
        }
    }

    private func loadServers() async {
        #if DEBUG
        if ParityAudit.current != nil { return }
        #endif
        groups = []
        serverError = nil
        guard appModel.canBrowseMCPConnections else { return }
        loadingServers = true
        defer { loadingServers = false }
        do {
            let loaded = try await repository.agentMCPTools()
            guard !Task.isCancelled, appModel.canBrowseMCPConnections else { return }
            groups = loaded
        } catch {
            if Task.isCancelled { return }
            if error.isUnauthorized { await onUnauthorized() }
            serverError = "Couldn’t load the MCP tool catalog. Existing choices have been kept."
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
                    Text(locked ? "Remove the attached files in Agent files to turn this off." : capability.subtitle)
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
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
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

    @ViewBuilder private func row(_ plugin: AgentToolPlugin, isAdded: Bool) -> some View {
        let actions = HStack {
            favoriteButton(.tool, plugin.key, name: plugin.name)
            Spacer()
            pluginAction(plugin, isAdded: isAdded)
        }
        if typeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 8) {
                pluginDescription(plugin, isAdded: isAdded)
                actions
            }
        } else {
            HStack(spacing: 8) {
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
                pluginDescription(plugin, isAdded: isAdded)
                Spacer(minLength: 4)
                pluginAction(plugin, isAdded: isAdded)
            }
        }
    }

    private func pluginDescription(_ plugin: AgentToolPlugin, isAdded: Bool) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(plugin.name)
            if let detail = plugin.detail, !detail.isEmpty {
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if plugin.needsSetup {
                Text(isAdded ? "Uses your credentials" : "Needs your credentials")
                    .font(.caption2)
                    .foregroundStyle(.orange)
            }
        }
    }

    @ViewBuilder private func pluginAction(_ plugin: AgentToolPlugin, isAdded: Bool) -> some View {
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

    private func load() async {
        #if DEBUG
        if let audit = ParityAudit.current {
            if audit.failed { loadError = audit.failure }
            else if !audit.loading && !audit.empty {
                catalog = [.init(key: "documents", name: "Project document search", detail: "Find shared project references.")]
            }
            return
        }
        #endif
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
            original = original?.rebasingActions(onto: serverTools, servers: serverKeys)
            selection = selection.rebasingActions(onto: serverTools, servers: serverKeys)
        }
        if let refreshed = try? await repository.agentActions(agentID: agentID) {
            actions = refreshed
        }
    }

    private func save() async {
        guard hasChanges, !toolsOutOfDate, !filesOutOfDate, !isSaving else { return }
        isSaving = true
        saveError = nil
        defer { isSaving = false }
        do {
            if !hasToolChanges, let originalCollaboration {
                _ = try await repository.updateAgentOrchestration(
                    id: agentID, from: originalCollaboration, to: collaboration
                )
            } else {
                let changes = originalCollaboration.map { collaboration.changes(since: $0) } ?? [:]
                let saved = try await repository.updateAgentTools(
                    id: agentID, selection: selection, collaboration: changes
                )
                original = saved
                selection = saved
            }
            originalCollaboration = collaboration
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
