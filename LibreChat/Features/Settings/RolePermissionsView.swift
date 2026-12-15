import LibreChatDomain
import LibreChatProtocol
import SwiftUI

/// The web's per-feature Admin Settings, gathered in one place: what each
/// role may do with prompts, agents, memories, MCP servers, skills, the
/// marketplace and API agents.
struct RolePermissionsView: View {
    let repository: LibreChatRepository
    let onSaved: @MainActor () async -> Void
    let onUnauthorized: @MainActor () async -> Void

    var body: some View {
        List {
            Section {
                ForEach(RolePermissionSection.allCases) { section in
                    NavigationLink(section.title) {
                        RolePermissionEditor(
                            section: section,
                            repository: repository,
                            onSaved: onSaved,
                            onUnauthorized: onUnauthorized
                        )
                    }
                }
            } footer: {
                Text("Changes apply to everyone with the selected role.")
            }
        }
        .navigationTitle("Admin Settings")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// The web's `AdminSettingsDialog` for one feature.
private struct RolePermissionEditor: View {
    let section: RolePermissionSection
    let repository: LibreChatRepository
    let onSaved: @MainActor () async -> Void
    let onUnauthorized: @MainActor () async -> Void

    @State private var roles = RolePermissionRules.systemRoles
    @State private var selectedRole = "USER"
    @State private var original: [String: Bool]?
    @State private var values: [String: Bool] = [:]
    @State private var picker: [String: Bool] = [:]
    @State private var loadFailed = false
    @State private var isSaving = false
    @State private var message: (text: String, isError: Bool)?
    @State private var isConfirmingLockout = false
    @State private var lockoutText = ""

    private var conflicts: Set<ShareScope> {
        section.sharingLabel == nil ? [] : ShareScope.conflicts(original, picker: picker)
    }

    private var sharingOn: Bool {
        ShareScope.allCases.contains { values[$0.permission] == true }
    }

    var body: some View {
        Form {
            Section {
                Picker("Role", selection: $selectedRole) {
                    ForEach(roles, id: \.self) { Text($0).tag($0) }
                }
                .disabled(isSaving)
            }
            if original == nil {
                Section {
                    if loadFailed {
                        Label("This role couldn't be loaded.", systemImage: "exclamationmark.triangle").foregroundStyle(.red)
                        Button("Retry") { Task { await load() } }
                    } else {
                        ProgressView().frame(maxWidth: .infinity)
                    }
                }
            } else {
                Section {
                    ForEach(section.toggles, id: \.permission) { toggle in
                        Toggle(toggle.label, isOn: binding(toggle.permission))
                    }
                }
                .disabled(isSaving)
                if let sharingLabel = section.sharingLabel {
                    sharingSection(sharingLabel).disabled(isSaving)
                }
                Section {
                    Button {
                        save()
                    } label: {
                        HStack {
                            Text("Save")
                            if isSaving { Spacer(); ProgressView() }
                        }
                    }
                    .disabled(isSaving)
                } footer: {
                    if let message {
                        Text(message.text).foregroundStyle(message.isError ? .red : .green)
                    }
                }
            }
        }
        .navigationTitle("Admin Settings - \(section.title)")
        .navigationBarTitleDisplayMode(.inline)
        .task { roles = await repository.editableRoleNames() }
        .task(id: selectedRole) { await load() }
        .alert("Turn off \(section.title) for admins?", isPresented: $isConfirmingLockout) {
            TextField("Type ADMIN to confirm", text: $lockoutText)
                .textInputAutocapitalization(.characters)
                .autocorrectionDisabled()
            Button("Cancel", role: .cancel) { lockoutText = "" }
            Button("Turn Off for Admins", role: .destructive) {
                guard lockoutText == RolePermissionRules.adminRole else { return }
                lockoutText = ""
                Task { await submit() }
            }
        } message: {
            Text("Saving this turns off \(section.title) for every admin, including you. Type ADMIN to confirm.")
        }
    }

    private func sharingSection(_ label: String) -> some View {
        Section {
            Toggle(isOn: Binding(
                get: { sharingOn },
                set: { on in
                    // Sharing has no bit of its own: off clears every scope, on starts with people.
                    values["SHARE"] = on
                    values["SHARE_GROUPS"] = false
                    values["SHARE_PUBLIC"] = false
                }
            )) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(label)
                    Text("Master switch for this role").font(.caption).foregroundStyle(.secondary)
                }
            }
            ForEach(ShareScope.allCases, id: \.self) { scope in
                Toggle(isOn: binding(scope.permission)) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(scope.label)
                        if let badge = scope.badge {
                            Text(badge).font(.caption2.weight(.semibold)).foregroundStyle(.green)
                        }
                        if let subtitle = scope.subtitle {
                            Text(subtitle).font(.caption).foregroundStyle(.secondary)
                        }
                        if conflicts.contains(scope), let warning = scope.warning {
                            Label(warning, systemImage: "exclamationmark.triangle.fill")
                                .font(.caption)
                                .foregroundStyle(.orange)
                        }
                    }
                }
                .disabled(!sharingOn)
                .padding(.leading, 12)
            }
        } footer: {
            Text("Applies to the \(selectedRole) role. Picking a scope turns on the directory lookup it needs. There is no separate People Picker panel, and you can't save a state that silently does nothing.")
        }
    }

    private func binding(_ permission: String) -> Binding<Bool> {
        Binding(get: { values[permission] ?? false }, set: { values[permission] = $0 })
    }

    private func load() async {
        original = nil
        loadFailed = false
        message = nil
        let role = selectedRole
        do {
            let snapshot = try await repository.rolePermissions(role: role)
            guard role == selectedRole else { return }
            let flags = RolePermissionRules.formValues(snapshot.flags(for: section.permissionType), section: section)
            picker = snapshot.flags(for: RolePermissionRules.peoplePickerType)
            original = flags
            values = flags
        } catch is CancellationError {
            return
        } catch {
            if error.isUnauthorized { await onUnauthorized() }
            if role == selectedRole { loadFailed = true }
        }
    }

    private func save() {
        guard let original else { return }
        if RolePermissionRules.revokesAdminUse(role: selectedRole, section: section, original: original, edited: values) {
            lockoutText = ""
            isConfirmingLockout = true
            return
        }
        Task { await submit() }
    }

    private func submit() async {
        isSaving = true
        defer { isSaving = false }
        let role = selectedRole
        do {
            try await repository.updateRolePermissions(role: role, section: section, flags: values)
            message = ("Saved!", false)
            await onSaved()
            if role == selectedRole { await load(); message = ("Saved!", false) }
        } catch {
            if error.isUnauthorized { await onUnauthorized() }
            var serverMessage: String?
            if case let LibreChatProtocolError.httpStatus(_, text, _) = error { serverMessage = text }
            message = (
                serverMessage?.contains(RolePermissionRules.lookupRequiredMessage) == true
                    ? "A sharing scope can't be on while the directory lookup it needs is off. Reload this role and try again."
                    : "There was an error saving your admin settings.",
                true
            )
        }
    }
}
