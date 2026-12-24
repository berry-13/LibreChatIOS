import LibreChatDomain
import SwiftUI
import UIKit

/// Personal API keys for the remote agents API, as in the web's Data
/// controls. A new key's secret is revealed once and never fetched again.
struct AgentAPIKeysView: View {
    let repository: LibreChatRepository

    @State private var grantsEnabled = false
    @State private var keys: [AgentAPIKey]?
    @State private var errorMessage: String?
    @State private var isCreating = false
    @State private var pendingDeletion: AgentAPIKey?
    /// Bumped by every confirmed create or delete, so a list fetched before
    /// the mutation cannot bring a deleted key back or drop a new one.
    @State private var revision = 0

    var body: some View {
        List {
            Section {
                if let keys {
                    if keys.isEmpty {
                        Text("No API keys yet.").foregroundStyle(.secondary)
                    }
                    ForEach(keys) { key in
                        Group {
                            if grantsEnabled && key.bound != true {
                                NavigationLink {
                                    KeyGrantAgentsView(repository: repository, key: key)
                                } label: {
                                    AgentAPIKeyRow(key: key)
                                }
                                .accessibilityHint("Manage MCP access by agent")
                            } else {
                                AgentAPIKeyRow(key: key)
                            }
                        }
                        .swipeActions {
                            Button("Delete", role: .destructive) { pendingDeletion = key }
                        }
                        .contextMenu {
                            Button("Delete", systemImage: "trash", role: .destructive) { pendingDeletion = key }
                        }
                    }
                } else if errorMessage == nil {
                    ProgressView().frame(maxWidth: .infinity)
                }
            } footer: {
                if grantsEnabled {
                    Text("Choose a personal key to manage MCP access for each agent.")
                }
                Text("Keys run the agents you can use through LibreChat's agents API. Treat them like passwords.")
            }

            if let errorMessage {
                Section {
                    Label(errorMessage, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red)
                }
            }
        }
        .navigationTitle("Agent API keys")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("Create key", systemImage: "plus") { isCreating = true }
                    // Creating before the first list lands would leave the
                    // existing keys out once the stale load is discarded.
                    .disabled(keys == nil)
            }
        }
        .refreshable { await load() }
        .task { await load() }
        .sheet(isPresented: $isCreating) {
            CreateAgentAPIKeySheet(repository: repository) { result in
                revision += 1
                keys = [result.key] + (keys ?? [])
            }
        }
        .confirmationDialog(
            "Delete \(pendingDeletion?.name ?? "this key")?",
            isPresented: Binding(get: { pendingDeletion != nil }, set: { if !$0 { pendingDeletion = nil } }),
            titleVisibility: .visible,
            presenting: pendingDeletion
        ) { key in
            Button("Delete", role: .destructive) { Task { await delete(key) } }
        } message: { _ in
            Text("Anything using this key stops working immediately.")
        }
    }

    private func load() async {
        let startedAt = revision
        do {
            let fetched = try await repository.agentAPIKeys()
            guard revision == startedAt else { return }
            grantsEnabled = fetched.grants
            keys = fetched.keys
            errorMessage = nil
        } catch is CancellationError {
            return
        } catch {
            errorMessage = error.userFacingMessage
        }
    }

    private func delete(_ key: AgentAPIKey) async {
        do {
            try await repository.deleteAgentAPIKey(id: key.id)
            revision += 1
            keys?.removeAll { $0.id == key.id }
            errorMessage = nil
        } catch {
            errorMessage = error.userFacingMessage
        }
    }
}

private struct AgentAPIKeyRow: View {
    let key: AgentAPIKey

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(key.name).font(.body.weight(.medium))
            Text("\(key.keyPrefix)…")
                .font(.system(.footnote, design: .monospaced))
                .foregroundStyle(.secondary)
            HStack(spacing: 6) {
                if let lastUsed = key.lastUsedAt {
                    Text("Used \(lastUsed, format: .relative(presentation: .named))")
                } else {
                    Text("Never used")
                }
                Text("·").accessibilityHidden(true)
                expiry
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            if key.ownChatsOnly == true {
                Text("Own chats only").font(.caption).foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private var expiry: some View {
        if let expiresAt = key.expiresAt {
            if expiresAt <= .now {
                Text("Expired").foregroundStyle(.red)
            } else {
                Text("Expires \(expiresAt, format: .dateTime.year().month(.abbreviated).day())")
                    .foregroundStyle(expiresAt.timeIntervalSinceNow < 14 * 86_400 ? Color.orange : Color.secondary)
            }
        } else {
            Text("No expiration")
        }
    }
}

private struct CreateAgentAPIKeySheet: View {
    let repository: LibreChatRepository
    let onCreated: (CreatedAgentAPIKey) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var draft = AgentAPIKeyDraft(name: "")
    @State private var isSaving = false
    @State private var errorMessage: String?
    @State private var created: CreatedAgentAPIKey?

    var body: some View {
        if let created {
            RevealAgentAPIKeySheet(created: created) { dismiss() }
        } else {
            form
        }
    }

    private var form: some View {
        NavigationStack {
            Form {
                Section("Name") {
                    TextField("My integration", text: $draft.name)
                        .textInputAutocapitalization(.never)
                        .submitLabel(.done)
                }
                Section {
                    Picker("Expiration", selection: $draft.expiresInDays) {
                        ForEach(AgentAPIKeyDraft.expiryChoices, id: \.self) { days in
                            Text(label(for: days)).tag(days)
                        }
                    }
                } footer: {
                    if let days = draft.expiresInDays {
                        Text("Expires on \(Date.now.addingTimeInterval(Double(days) * 86_400), format: .dateTime.year().month(.abbreviated).day()).")
                    } else {
                        Text("This key never expires.")
                    }
                }
                Section {
                    Toggle("Only run when every MCP server is ready", isOn: $draft.requiresReadyMCPServers)
                } footer: {
                    Text("Runs this key starts are refused when an MCP server the agent uses needs sign-in, is unavailable or is not set up. Otherwise the run goes on without that server.")
                }
                Section {
                    Toggle("Only chats this key has taken part in", isOn: $draft.ownChatsOnly)
                } footer: {
                    Text("The key can continue a chat from the last answer it received and see what came before that answer. Your other chats stay out of its reach. You can't change this after you create the key.")
                }
                if let errorMessage {
                    Section { Label(errorMessage, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red) }
                }
            }
            .navigationTitle("New API key")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() }.disabled(isSaving) }
                ToolbarItem(placement: .confirmationAction) {
                    if isSaving {
                        ProgressView()
                    } else {
                        Button("Create") { Task { await create() } }
                            .disabled(draft.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
            }
        }
        .interactiveDismissDisabled(isSaving)
    }

    private func label(for days: Int?) -> String {
        switch days {
        case nil: "Never"
        case 365: "1 year"
        case let days?: "\(days) days"
        }
    }

    private func create() async {
        isSaving = true
        defer { isSaving = false }
        do {
            let result = try await repository.createAgentAPIKey(draft)
            onCreated(result)
            created = result
        } catch {
            errorMessage = error.userFacingMessage
        }
    }
}

private struct RevealAgentAPIKeySheet: View {
    let created: CreatedAgentAPIKey
    let onDone: () -> Void

    @State private var didCopy = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text(created.secret)
                        .font(.system(.body, design: .monospaced))
                        .textSelection(.enabled)
                    Button(didCopy ? "Copied" : "Copy key", systemImage: didCopy ? "checkmark" : "doc.on.doc") {
                        UIPasteboard.general.string = created.secret
                        didCopy = true
                    }
                } header: {
                    Text(created.key.name)
                } footer: {
                    Text("Copy your API key now. You won't be able to see it again.")
                }
            }
            .navigationTitle("API key created")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done", action: onDone) }
            }
        }
        .interactiveDismissDisabled()
    }
}

struct KeyGrantAgentsView: View {
    let repository: LibreChatRepository
    let key: AgentAPIKey

    @State private var agents: [KeyGrantAgent]?
    @State private var query = ""
    @State private var errorMessage: String?
    @State private var attempt = 0
    @State private var selection: KeyGrantAgent?

    private var results: [KeyGrantAgent] {
        (agents ?? []).filter {
            query.isEmpty || $0.title.localizedStandardContains(query) || $0.id.localizedStandardContains(query)
        }
    }

    var body: some View {
        List {
            Section {
                LabeledContent("Key", value: key.name)
            } footer: {
                Text("Choose an agent to review which MCP tools it can use with this key. Agents without a grant cannot use MCP tools with this key.")
            }
            if let errorMessage {
                Section {
                    Text(errorMessage)
                    Button("Try again") { attempt += 1 }
                }
            } else if let agents {
                if agents.isEmpty {
                    ContentUnavailableView("No eligible agents", systemImage: "person.crop.circle")
                } else if results.isEmpty {
                    ContentUnavailableView.search(text: query)
                } else {
                    Section("Agents") {
                        ForEach(results) { agent in
                            Button { selection = agent } label: {
                                VStack(alignment: .leading) {
                                    Text(agent.title)
                                    if agent.title != agent.id {
                                        Text(agent.id).font(.caption).foregroundStyle(.secondary)
                                    }
                                }
                            }
                        }
                    }
                }
            } else {
                ProgressView("Loading agents…")
            }
        }
        .navigationTitle("MCP access")
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $query, prompt: "Search agents")
        .task(id: attempt) {
            #if DEBUG
            if let audit = ParityAudit.current {
                if audit.failed { errorMessage = audit.failure }
                else if !audit.loading { agents = audit.empty ? [] : [audit.grantAgent] }
                return
            }
            #endif
            errorMessage = nil
            do {
                agents = try await repository.keyGrantAgents()
            } catch {
                if !Task.isCancelled { errorMessage = error.userFacingMessage }
            }
        }
        .sheet(item: $selection) { agent in
            KeyGrantSheet(repository: repository, key: key, agent: agent)
        }
    }
}

struct KeyGrantSheet: View {
    let repository: LibreChatRepository
    let key: AgentAPIKey
    let agent: KeyGrantAgent

    @Environment(\.dismiss) private var dismiss
    @State private var draft: KeyGrantDraft?
    @State private var hours = "1"
    @State private var attempt = 0
    @State private var message: String?
    @State private var failure: String?
    @State private var saving = false
    @State private var confirmingRevoke = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    LabeledContent("Key", value: key.name)
                    LabeledContent("Agent", value: agent.title)
                    if agent.title != agent.id {
                        Text(agent.id).font(.caption).foregroundStyle(.secondary)
                    }
                }
                if let failure {
                    Section {
                        Label(failure, systemImage: "exclamationmark.triangle")
                        Button("Reload access") { attempt += 1 }
                    }
                } else if let draft {
                    grantSections(draft)
                } else {
                    ProgressView("Loading access…")
                }
            }
            .disabled(saving)
            .navigationTitle("MCP access")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }.disabled(saving)
                }
                if saving {
                    ToolbarItem(placement: .primaryAction) { ProgressView() }
                }
            }
            .task(id: attempt) { await load() }
            .confirmationDialog("Revoke MCP access for \(agent.title) with \(key.name)?",
                                isPresented: $confirmingRevoke, titleVisibility: .visible) {
                Button("Revoke access", role: .destructive) { Task { await save(revoke: true) } }
            }
        }
        .interactiveDismissDisabled(saving)
    }

    @ViewBuilder
    private func grantSections(_ draft: KeyGrantDraft) -> some View {
        let grant = draft.grant
        Section {
            LabeledContent("Access", value: status(grant.state))
            if let expires = grant.expiresAt, grant.state != .revoked {
                LabeledContent("Expiration", value: expires.formatted(date: .abbreviated, time: .shortened))
            }
            if let message { Label(message, systemImage: "checkmark.circle") }
            if grant.canRevoke {
                Button("Revoke access", role: .destructive) { confirmingRevoke = true }
            }
        } footer: {
            if grant.state == .changed {
                Text("The agent or its tools changed. Review access before granting it again.")
            } else if grant.offer == nil {
                Text("This server has no new access to offer for this agent.")
            }
        }

        ForEach(grant.targets) { target in
            serverSection(target, draft: draft)
        }
        if let offer = grant.offer {
            Section {
                TextField("Hours", text: Binding(
                    get: { hours },
                    set: { value in
                        hours = value
                        self.draft?.hours = Int(value) ?? 0
                        message = nil
                    }
                ))
                .keyboardType(.numberPad)
                Button("Grant access") { Task { await save(revoke: false) } }
                    .disabled(!draft.canConfirm)
            } header: {
                Text("Duration in hours")
            } footer: {
                Text("Choose at least one tool and enter 1 to \(offer.maxLifetimeHours) hours. This replaces any previous grant. Unselected tools will be refused.")
            }
        }
    }

    private func serverSection(_ target: KeyMCPGrant.Target, draft: KeyGrantDraft) -> some View {
        let resource = target.resource
        let changed = draft.grant.changed[target.id] ?? []
        return Section {
            Text(resource.url).font(.subheadline).textSelection(.enabled)
            DisclosureGroup("Connection details") {
                LabeledContent("Credentials", value: resource.credentialMode.replacingOccurrences(of: "_", with: " "))
                if let issuer = resource.issuer { LabeledContent("Issuer", value: issuer) }
                if let audience = resource.audience { LabeledContent("Audience", value: audience) }
                if !resource.scopes.isEmpty {
                    LabeledContent("Scopes", value: resource.scopes.joined(separator: ", "))
                }
            }
            if !changed.isEmpty {
                Label("Review changes to \(changed.joined(separator: ", "))", systemImage: "exclamationmark.triangle")
                    .font(.footnote)
            }
            if draft.grant.offer != nil {
                ForEach(target.tools, id: \.self) { tool in
                    Toggle(toolTitle(tool), isOn: Binding(
                        get: { self.draft?.allowed[target.id]?.contains(tool) == true },
                        set: { enabled in
                            self.draft?.set(tool, on: target.id, enabled: enabled)
                            message = nil
                        }
                    ))
                }
            } else {
                ForEach(draft.grant.allowed[target.id] ?? [], id: \.self) { tool in
                    Text(toolTitle(tool))
                }
            }
        } header: {
            Text(resource.serverName).textCase(nil)
        }
    }

    private func toolTitle(_ tool: String) -> String {
        tool == KeyGrantDraft.allTools ? "All tools on this server" : tool
    }

    private func status(_ state: KeyMCPGrant.State) -> String {
        switch state {
        case .missing: "No grant"
        case .active: "Active"
        case .expired: "Expired"
        case .revoked: "Revoked"
        case .changed: "Needs review"
        case .unsupported: "Unavailable"
        }
    }

    private func load() async {
        failure = nil
        draft = nil
        hours = "1"
        #if DEBUG
        if let audit = ParityAudit.current {
            if audit.failed { failure = audit.failure }
            else if !audit.loading { draft = audit.grant }
            return
        }
        #endif
        do {
            let grant = try await repository.keyGrant(keyID: key.id, agentID: agent.id)
            guard !Task.isCancelled else { return }
            draft = KeyGrantDraft(grant: grant)
        } catch {
            if !Task.isCancelled { failure = error.userFacingMessage }
        }
    }

    private func save(revoke: Bool) async {
        guard !saving, let current = draft else { return }
        saving = true
        defer { saving = false }
        message = nil
        do {
            if revoke {
                try await repository.revokeKeyGrant(keyID: key.id, agentID: agent.id, grant: current.grant)
                await load()
            } else {
                let updated = try await repository.confirmKeyGrant(keyID: key.id, agentID: agent.id, draft: current)
                draft = KeyGrantDraft(grant: updated)
                hours = "1"
                message = "Access saved"
            }
        } catch {
            draft = nil
            failure = "The change could not be confirmed. Reload access before trying again."
        }
    }
}
