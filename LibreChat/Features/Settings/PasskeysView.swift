import AuthenticationServices
import LibreChatDomain
import SwiftUI
import UIKit

/// The account's passkeys: rename and remove, as in the web's security
/// settings. Removal takes the account password. A passkey is added on the
/// server's own pages in the secure sign-in sheet, where Safari can run the
/// ceremony for the server's origin without Associated Domains.
struct PasskeysView: View {
    let repository: LibreChatRepository
    var serverURL: URL?

    @State private var registration = PasskeyRegistrationSheet()
    @State private var isExplainingRegistration = false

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
                Text("Passkey sign-in in this app needs a server that supports mobile sign-in. You can rename and remove passkeys here.")
            }
            if serverURL != nil {
                Section {
                    Button("Add a passkey", systemImage: "plus") { isExplainingRegistration = true }
                }
            }
            if let errorMessage {
                Section { Label(errorMessage, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red) }
            }
        }
        .navigationTitle("Passkeys")
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await load() }
        .task { await load() }
        .alert("Add a passkey", isPresented: $isExplainingRegistration) {
            Button("Cancel", role: .cancel) {}
            Button("Continue") {
                guard let serverURL else { return }
                Task {
                    await registration.present(serverURL)
                    // The list is the only result the sheet hands back.
                    await load()
                }
            }
        } message: {
            Text("LibreChat opens in a secure sheet. Sign in if asked, open Settings, then Account, then Passkeys, and add one there. Close the sheet when you are done.")
        }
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

/// Opens the server in an `ASWebAuthenticationSession`, which shares Safari's
/// cookies and runs WebAuthn for the server's own origin. It has no callback:
/// the session ends when the person closes the sheet.
@MainActor
final class PasskeyRegistrationSheet: NSObject, ASWebAuthenticationPresentationContextProviding {
    private var session: ASWebAuthenticationSession?

    func present(_ serverURL: URL) async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let session = ASWebAuthenticationSession(url: serverURL, callbackURLScheme: "librechat") { _, _ in
                continuation.resume()
            }
            session.presentationContextProvider = self
            session.prefersEphemeralWebBrowserSession = false
            self.session = session
            if !session.start() {
                self.session = nil
                continuation.resume()
            }
        }
        session = nil
    }

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
            .first(where: \.isKeyWindow) ?? ASPresentationAnchor()
    }
}
