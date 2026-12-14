import LibreChatDomain
import LibreChatProtocol
import SwiftUI
import UIKit

/// The web's Data controls > Code environments: pair a librechat-code worker
/// running on a machine the user controls, watch its status, set what it may
/// do without asking, and revoke it.
struct CodeEnvironmentsView: View {
    let repository: LibreChatRepository
    let onUnauthorized: @MainActor () async -> Void

    @State private var list: CodeEnvironmentList?
    @State private var loadFailed = false
    @State private var errorMessage: String?
    @State private var name = ""
    @State private var controlPlaneID = ""
    @State private var isPairing = false
    @State private var pairing: CodeWorkerPairing?
    @State private var removing: CodeEnvironmentSummary?
    @State private var isRemoving = false
    @State private var savingPermission: String?

    private var selectedControlPlane: String {
        controlPlaneID.isEmpty ? (list?.controlPlanes.first?.id ?? "") : controlPlaneID
    }

    var body: some View {
        List {
            Section {
                pairingControls
            } header: {
                Text("Connect a worker")
            } footer: {
                Text("Connect a sandboxed librechat-code worker running on a VM you control. The worker connects outbound and must be configured with its own sandbox and network policy.")
            }
            if let pairing {
                WorkerCommandSection(pairing: pairing)
            }
            if let environments = list?.environments, !environments.isEmpty {
                Section("Environments") {
                    ForEach(environments) { environment in
                        environmentRow(environment)
                    }
                }
            }
            if let errorMessage {
                Section { Label(errorMessage, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red) }
            }
        }
        .navigationTitle("Code environments")
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await load() }
        .task { await load() }
        .task(id: pairing) {
            // The code is shown once and only until it expires.
            guard let pairing else { return }
            let remaining = pairing.expiry.map { $0.timeIntervalSinceNow } ?? 0
            if remaining > 0 { try? await Task.sleep(for: .seconds(remaining)) }
            if !Task.isCancelled, self.pairing == pairing { self.pairing = nil }
        }
        .alert(
            "Remove code environment?",
            isPresented: Binding(get: { removing != nil }, set: { if !$0, !isRemoving { removing = nil } }),
            presenting: removing
        ) { environment in
            Button("Cancel", role: .cancel) {}
            Button("Delete", role: .destructive) { Task { await remove(environment) } }
        } message: { _ in
            Text("This revokes the worker before removing it from LibreChat. Its sandbox files remain on your VM.")
        }
    }

    @ViewBuilder
    private var pairingControls: some View {
        if list == nil, !loadFailed {
            ProgressView("Loading").frame(maxWidth: .infinity)
        } else if loadFailed {
            Text("Code environments could not be loaded. Try again shortly.").foregroundStyle(.red)
        } else if let planes = list?.controlPlanes, !planes.isEmpty {
            TextField("My development VM", text: $name)
                .textInputAutocapitalization(.never)
                .onChange(of: name) { _, value in
                    if value.count > LibreChatCodeEnvironmentsAPI.nameMaxLength {
                        name = String(value.prefix(LibreChatCodeEnvironmentsAPI.nameMaxLength))
                    }
                }
                .accessibilityLabel("Name")
            if planes.count > 1 {
                Picker("Code control plane", selection: Binding(get: { selectedControlPlane }, set: { controlPlaneID = $0 })) {
                    ForEach(planes) { plane in Text(plane.name).tag(plane.id) }
                }
            } else {
                LabeledContent("Code control plane", value: planes[0].name)
            }
            Button {
                Task { await pair() }
            } label: {
                HStack {
                    Text("Connect VM")
                    if isPairing { Spacer(); ProgressView() }
                }
            }
            .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isPairing)
        } else {
            Text("This LibreChat instance has not enabled self-service code workers.").foregroundStyle(.secondary)
        }
    }

    private func environmentRow(_ environment: CodeEnvironmentSummary) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(environment.name).font(.body.weight(.medium)).lineLimit(1)
                    Text(environment.id).font(.caption).foregroundStyle(.secondary).lineLimit(1).textSelection(.enabled)
                }
                Spacer(minLength: 8)
                CodeEnvironmentStatusBadge(environmentID: environment.id, repository: repository)
            }
            ForEach(environment.editablePermissions, id: \.self) { category in
                if let field = environment.configSchema?.permissions?[category] {
                    permissionPicker(environment, category: category, field: field)
                }
            }
        }
        .padding(.vertical, 2)
        .swipeActions {
            if environment.canDelete {
                Button("Delete", role: .destructive) { removing = environment }
            }
        }
        .contextMenu {
            if environment.canDelete {
                Button("Delete", systemImage: "trash", role: .destructive) { removing = environment }
            }
        }
    }

    private func permissionPicker(
        _ environment: CodeEnvironmentSummary,
        category: CodeEnvironmentPermissionCategory,
        field: CodeEnvironmentPermissionField
    ) -> some View {
        let value = field.effective(environment.settings?.permission(category))
        return Picker(category == .fileWrite ? "File changes" : "Commands and code", selection: Binding(
            get: { value },
            set: { next in
                guard next != value else { return }
                Task { await update(environment, category: category, value: next) }
            }
        )) {
            ForEach(field.allowed, id: \.self) { decision in
                Text(Self.label(decision)).tag(decision)
            }
        }
        .disabled(savingPermission != nil)
    }

    static func label(_ decision: CodeEnvironmentPermission) -> String {
        switch decision {
        case .allow: "Allow"
        case .ask: "Ask every time"
        case .deny: "Deny"
        }
    }

    private func load() async {
        do {
            list = try await repository.codeEnvironments()
            loadFailed = false
        } catch is CancellationError {
            return
        } catch {
            await handle(error)
            if list == nil { loadFailed = true }
        }
    }

    private func pair() async {
        guard !isPairing else { return }
        isPairing = true
        defer { isPairing = false }
        do {
            let result = try await repository.pairCodeEnvironment(name: name, controlPlaneID: selectedControlPlane)
            name = ""
            pairing = result.pairing
            errorMessage = nil
            await load()
        } catch {
            await handle(error)
            errorMessage = "Could not create the code environment"
        }
    }

    private func update(_ environment: CodeEnvironmentSummary, category: CodeEnvironmentPermissionCategory, value: CodeEnvironmentPermission) async {
        savingPermission = environment.id
        defer { savingPermission = nil }
        do {
            let saved = try await repository.updateCodeEnvironmentPermission(id: environment.id, category: category, value: value)
            if let index = list?.environments.firstIndex(where: { $0.id == saved.id }) {
                list?.environments[index] = saved
            }
            errorMessage = nil
        } catch {
            await handle(error)
            errorMessage = "Could not save code environment permissions"
        }
    }

    private func remove(_ environment: CodeEnvironmentSummary) async {
        isRemoving = true
        defer {
            isRemoving = false
            removing = nil
        }
        do {
            try await repository.removeCodeEnvironment(id: environment.id)
            list?.environments.removeAll { $0.id == environment.id }
            errorMessage = nil
            await load()
        } catch {
            await handle(error)
            errorMessage = "Could not revoke the code environment"
        }
    }

    private func handle(_ error: Error) async {
        if error.isUnauthorized { await onUnauthorized() }
    }
}

/// The worker's live status, polled while the row is on screen, as the web
/// polls it every ten seconds.
private struct CodeEnvironmentStatusBadge: View {
    let environmentID: String
    let repository: LibreChatRepository
    @State private var status: CodeEnvironmentStatus?
    @State private var failed = false

    var body: some View {
        VStack(alignment: .trailing, spacing: 2) {
            Text(label)
                .font(.caption.weight(.semibold))
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .foregroundStyle(tint)
                .background(tint.opacity(0.14), in: Capsule())
            if let caption = status?.caption {
                Text(caption).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Status: \(label)")
        .task(id: environmentID) {
            while !Task.isCancelled {
                do {
                    status = try await repository.codeEnvironmentStatus(id: environmentID)
                    failed = false
                } catch is CancellationError {
                    return
                } catch {
                    failed = true
                }
                try? await Task.sleep(for: LibreChatCodeEnvironmentsAPI.statusInterval)
            }
        }
    }

    private var label: String {
        if failed, status == nil { return "Status unavailable" }
        switch status?.status {
        case nil: return "Checking"
        case .offline: return "Offline"
        case .starting: return "Starting"
        case .ready: return "Ready"
        }
    }

    private var tint: Color {
        if failed, status == nil { return .orange }
        switch status?.status {
        case nil: return .secondary
        case .offline: return .red
        case .starting: return .orange
        case .ready: return .green
        }
    }
}

/// The one-time pair-and-run commands for the new worker.
private struct WorkerCommandSection: View {
    let pairing: CodeWorkerPairing
    @State private var shell: CodeWorkerShell = .posix
    @State private var copied = false

    var body: some View {
        let command = shell.setupCommand(for: pairing)
        Section {
            Picker("Shell", selection: $shell) {
                Text("macOS / Linux / WSL2").tag(CodeWorkerShell.posix)
                Text("Windows PowerShell").tag(CodeWorkerShell.powershell)
            }
            Text(command)
                .font(.caption.monospaced())
                .textSelection(.enabled)
            Button(copied ? "Copied" : "Copy to clipboard", systemImage: copied ? "checkmark" : "doc.on.doc") {
                UIPasteboard.general.string = command
                copied = true
            }
        } header: {
            Text("One-time worker command")
        } footer: {
            Text("Run these commands on your machine to pair the worker and start a persistent default workspace with the native sandbox. The pairing code expires shortly and is shown only once.")
        }
        .onChange(of: shell) { _, _ in copied = false }
    }
}
