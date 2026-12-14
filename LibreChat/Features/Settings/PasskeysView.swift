import LibreChatDomain
import SwiftUI

/// The account's passkeys: rename and remove, as in the web's security
/// settings. Removal takes the account password.
struct PasskeysView: View {
    let repository: LibreChatRepository

    @State private var passkeys: [Passkey]?
    @State private var errorMessage: String?
    @State private var renaming: Passkey?
    @State private var newName = ""
    @State private var removing: Passkey?
    @State private var password = ""

    var body: some View {
        List {
            Section {
                if let passkeys {
                    if passkeys.isEmpty {
                        Text("No passkeys yet.").foregroundStyle(.secondary)
                    }
                    ForEach(passkeys) { passkey in
                        row(passkey)
                            .swipeActions {
                                Button("Remove", role: .destructive) { beginRemoval(passkey) }
                                Button("Rename") { beginRename(passkey) }
                            }
                            .contextMenu {
                                Button("Rename", systemImage: "pencil") { beginRename(passkey) }
                                Button("Remove", systemImage: "trash", role: .destructive) { beginRemoval(passkey) }
                            }
                    }
                } else if errorMessage == nil {
                    ProgressView().frame(maxWidth: .infinity)
                }
            } footer: {
                Text("Add passkeys from LibreChat in a web browser. You can rename and remove them here.")
            }
            if let errorMessage {
                Section { Label(errorMessage, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red) }
            }
        }
        .navigationTitle("Passkeys")
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await load() }
        .task { await load() }
        .alert("Rename passkey", isPresented: isPresenting($renaming), presenting: renaming) { passkey in
            TextField("Name", text: $newName)
            Button("Cancel", role: .cancel) {}
            Button("Save") { Task { await rename(passkey) } }
        }
        .alert(
            "Remove \(removing?.name ?? "passkey")?",
            isPresented: isPresenting($removing),
            presenting: removing
        ) { passkey in
            SecureField("Account password", text: $password)
            Button("Cancel", role: .cancel) { password = "" }
            Button("Remove", role: .destructive) { Task { await remove(passkey) } }
        } message: { _ in
            Text("Enter your password to confirm. You can no longer sign in with this passkey.")
        }
    }

    private func row(_ passkey: Passkey) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(passkey.name).font(.body.weight(.medium))
            HStack(spacing: 6) {
                Text(passkey.deviceType == "multiDevice" || passkey.backedUp ? "Synced" : "This device only")
                if let lastUsed = passkey.lastUsedAt {
                    Text("·").accessibilityHidden(true)
                    Text("Used \(lastUsed, format: .relative(presentation: .named))")
                } else if let created = passkey.createdAt {
                    Text("·").accessibilityHidden(true)
                    Text("Added \(created, format: .dateTime.year().month(.abbreviated).day())")
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }

    private func isPresenting(_ item: Binding<Passkey?>) -> Binding<Bool> {
        Binding(get: { item.wrappedValue != nil }, set: { if !$0 { item.wrappedValue = nil } })
    }

    private func beginRename(_ passkey: Passkey) {
        newName = passkey.name
        renaming = passkey
    }

    private func beginRemoval(_ passkey: Passkey) {
        password = ""
        removing = passkey
    }

    private func load() async {
        do {
            passkeys = try await repository.passkeys()
            errorMessage = nil
        } catch is CancellationError {
            return
        } catch {
            errorMessage = error.userFacingMessage
        }
    }

    private func rename(_ passkey: Passkey) async {
        do {
            let updated = try await repository.renamePasskey(id: passkey.id, to: newName)
            if let index = passkeys?.firstIndex(where: { $0.id == passkey.id }) {
                passkeys?[index] = updated
            }
            errorMessage = nil
        } catch {
            errorMessage = error.userFacingMessage
        }
    }

    private func remove(_ passkey: Passkey) async {
        let confirmation = password
        password = ""
        do {
            try await repository.removePasskey(id: passkey.id, password: confirmation)
            passkeys?.removeAll { $0.id == passkey.id }
            errorMessage = nil
        } catch {
            errorMessage = error.userFacingMessage
        }
    }
}
