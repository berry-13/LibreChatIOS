import LibreChatDomain
import SwiftUI
import UIKit

/// Personal API keys for the remote agents API, as in the web's Data
/// controls. A new key's secret is revealed once and never fetched again.
struct AgentAPIKeysView: View {
    let repository: LibreChatRepository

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
                        AgentAPIKeyRow(key: key)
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
            keys = fetched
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
