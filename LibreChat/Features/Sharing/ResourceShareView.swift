import LibreChatDomain
import LibreChatProtocol
import SwiftUI

/// The web's share dialog for an ACL resource: who has access and with which
/// role, plus access for everyone, limited to what this account's role may grant.
struct ResourceShareView: View {
    let resourceType: ShareableResourceType
    let resourceID: String
    let resourceName: String
    let repository: LibreChatRepository
    let onUnauthorized: @MainActor () async -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var scopes = ShareScopes(principalTypes: [], everyone: false)
    @State private var roles: [ShareAccessRole] = []
    @State private var current: ResourceShareState?
    @State private var draft = ResourceShareState(principals: [], isPublic: false, publicRoleID: nil)
    @State private var loadError: String?
    @State private var saveError: String?
    @State private var isSaving = false
    @State private var isAdding = false

    private var hasChanges: Bool {
        guard let current else { return false }
        return draft != current
    }

    private var hasOwner: Bool {
        let owner = resourceType.ownerRoleID
        return draft.principals.contains { $0.accessRoleID == owner }
            || (draft.isPublic && draft.publicRoleID == owner)
    }

    var body: some View {
        NavigationStack {
            Form {
                if let loadError {
                    ContentUnavailableView {
                        Label("Couldn’t load sharing", systemImage: "person.2.slash")
                    } description: {
                        Text(loadError)
                    } actions: {
                        Button("Try again") { Task { await load() } }
                    }
                } else if current == nil {
                    HStack { Spacer(); ProgressView(); Spacer() }
                } else {
                    if resourceType == .eventConnection {
                        Text(resourceName).font(.headline).fixedSize(horizontal: false, vertical: true)
                    }
                    peopleSection
                    if scopes.everyone {
                        Section {
                            Toggle("Share with everyone", isOn: Binding(
                                get: { draft.isPublic },
                                set: { isOn in
                                    draft.isPublic = isOn
                                    if !isOn || draft.publicRoleID == nil {
                                        draft.publicRoleID = resourceType.viewerRoleID
                                    }
                                }
                            ))
                            if draft.isPublic {
                                rolePicker("Everyone's role", selection: Binding(
                                    get: { draft.publicRoleID ?? resourceType.viewerRoleID },
                                    set: { draft.publicRoleID = $0 }
                                ))
                            }
                        }
                    }
                    if hasChanges && !hasOwner {
                        Label("At least one owner is required", systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.red)
                    }
                    if let saveError {
                        Text(saveError).foregroundStyle(.red)
                    }
                }
            }
            .navigationTitle(resourceType == .eventConnection ? "Share" : "Share \(resourceName)")
            .disabled(isSaving)
            .interactiveDismissDisabled(isSaving)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }.disabled(isSaving)
                }
                ToolbarItem(placement: .confirmationAction) {
                    if isSaving {
                        ProgressView()
                    } else {
                        Button("Save") { Task { await save() } }
                            .disabled(!hasChanges || !hasOwner)
                    }
                }
            }
            .task { await load() }
            .sheet(isPresented: $isAdding) {
                PrincipalSearchSheet(
                    repository: repository,
                    types: scopes.principalTypes,
                    existing: Set(draft.principals.map(\.id)),
                    onUnauthorized: onUnauthorized
                ) { principal in
                    var grant = principal
                    grant.accessRoleID = resourceType.viewerRoleID
                    draft.principals.append(grant)
                }
            }
        }
    }

    @ViewBuilder
    private var peopleSection: some View {
        Section {
            if draft.principals.isEmpty {
                Text("Only you have access.")
                    .foregroundStyle(.secondary)
            }
            ForEach(draft.principals) { principal in
                let canEdit = scopes.principalTypes.contains(principal.type)
                VStack(alignment: .leading, spacing: 6) {
                    Label {
                        VStack(alignment: .leading) {
                            Text(principal.name)
                            if let email = principal.email, email != principal.name {
                                Text(email).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    } icon: {
                        Image(systemName: icon(for: principal.type))
                    }
                    rolePicker("Role", selection: Binding(
                        get: { principal.accessRoleID ?? resourceType.viewerRoleID },
                        set: { role in
                            guard let index = draft.principals.firstIndex(where: { $0.id == principal.id }) else { return }
                            draft.principals[index].accessRoleID = role
                        }
                    ))
                    .disabled(!canEdit)
                }
                .deleteDisabled(!canEdit)
            }
            .onDelete { offsets in
                draft.principals.remove(atOffsets: offsets)
            }
            if !scopes.principalTypes.isEmpty {
                Button("Add people or groups", systemImage: "person.badge.plus") { isAdding = true }
            }
        } header: {
            Text("People and groups")
        } footer: {
            if scopes.principalTypes.isEmpty {
                Text("Your role cannot share this with specific people or groups.")
            }
        }
    }

    private func rolePicker(_ title: String, selection: Binding<String>) -> some View {
        Picker(title, selection: selection) {
            ForEach(roles) { role in
                Text(role.label).tag(role.accessRoleId)
            }
        }
    }

    private func icon(for type: String) -> String {
        switch type {
        case "group": "person.3"
        case "role": "person.badge.shield.checkmark"
        default: "person"
        }
    }

    private func load() async {
        loadError = nil
        do {
            async let scopesValue = repository.shareScopes(for: resourceType)
            async let rolesValue = repository.shareRoles(resourceType)
            async let stateValue = repository.shareState(resourceType, id: resourceID)
            let (loadedScopes, loadedRoles, state) = try await (scopesValue, rolesValue, stateValue)
            scopes = loadedScopes
            roles = loadedRoles
            current = state
            draft = state
        } catch {
            if error.isUnauthorized {
                await onUnauthorized()
            } else if !(error is CancellationError) {
                loadError = error.userFacingMessage
            }
        }
    }

    private func save() async {
        guard !isSaving, let current else { return }
        isSaving = true
        defer { isSaving = false }
        saveError = nil
        do {
            try await repository.updateSharing(resourceType, id: resourceID, from: current, to: draft)
            dismiss()
        } catch {
            if error.isUnauthorized {
                await onUnauthorized()
            } else {
                saveError = error.userFacingMessage
            }
        }
    }
}

/// Searches the people picker for users, groups or roles the caller may grant.
private struct PrincipalSearchSheet: View {
    let repository: LibreChatRepository
    let types: [String]
    let existing: Set<String>
    let onUnauthorized: @MainActor () async -> Void
    let onSelect: (SharePrincipal) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var results: [SharePrincipal] = []
    @State private var error: String?

    var body: some View {
        NavigationStack {
            List {
                if query.trimmingCharacters(in: .whitespaces).count < 2 {
                    Text("Type at least two characters of a name or email.")
                        .foregroundStyle(.secondary)
                }
                ForEach(results.filter { !existing.contains($0.id) }) { principal in
                    Button {
                        onSelect(principal)
                        dismiss()
                    } label: {
                        VStack(alignment: .leading) {
                            Text(principal.name)
                            Text(principal.email ?? principal.type.capitalized)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                if let error {
                    Text(error).foregroundStyle(.red)
                }
            }
            .navigationTitle("Add people or groups")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $query, prompt: "Search for people or groups by name or email")
            .task(id: query) {
                let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
                guard trimmed.count >= 2 else {
                    results = []
                    return
                }
                try? await Task.sleep(for: .milliseconds(300))
                guard !Task.isCancelled else { return }
                do {
                    let found = try await repository.searchPrincipals(trimmed, types: types)
                    guard !Task.isCancelled else { return }
                    results = found
                    error = nil
                } catch {
                    if error.isUnauthorized {
                        await onUnauthorized()
                    } else if !(error is CancellationError) {
                        self.error = error.userFacingMessage
                    }
                }
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
        }
    }
}
