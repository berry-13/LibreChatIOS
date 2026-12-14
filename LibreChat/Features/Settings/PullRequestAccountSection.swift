import LibreChatDomain
import SwiftUI

/// The web's Connected accounts row: the provider account pull requests are
/// looked up with. Connecting runs on the server's own Settings page in the
/// secure sign-in sheet, since the provider's callback must land in the
/// browser that started it; disconnecting and the status are native.
struct PullRequestAccountSection: View {
    let repository: LibreChatRepository
    let serverURL: URL?
    let onUnauthorized: @MainActor () async -> Void

    @State private var status: PullRequestConnection?
    @State private var advertised: PullRequestProvider?
    @State private var statusFailed = false
    @State private var isChecking = true
    @State private var isExplainingConnect = false
    @State private var isConfirmingDisconnect = false
    @State private var isDisconnecting = false
    @State private var disconnectFailed = false
    @State private var sheet = PasskeyRegistrationSheet()

    private var provider: PullRequestProvider? { status?.provider ?? advertised }
    private var name: String { provider?.name ?? "Account" }

    var body: some View {
        Group {
            if PullRequestConnection.showsRow(status: status, advertised: advertised) || (statusFailed && advertised != nil) {
                Section {
                    LabeledContent {
                        statusLabel
                    } label: {
                        Label(name, systemImage: "arrow.triangle.pull")
                    }
                    if status?.connected == true {
                        Button("Disconnect", role: .destructive) { isConfirmingDisconnect = true }
                            .disabled(isDisconnecting)
                            .accessibilityLabel("Disconnect \(name)")
                    } else if statusFailed {
                        Button("Retry") { Task { await load() } }
                    } else if serverURL != nil, status?.configured == true {
                        Button("Connect") { isExplainingConnect = true }
                            .accessibilityLabel("Connect \(name)")
                    }
                    if disconnectFailed {
                        Text("Couldn't disconnect. Try again.").font(.footnote).foregroundStyle(.red)
                    }
                } header: {
                    Text("Connected accounts")
                } footer: {
                    Text(status?.isUnused == true
                        ? "Pull requests no longer use this account. Disconnect it to remove it."
                        : "Look up pull requests with your own account")
                }
            }
        }
        .task { await load() }
        .alert("Connect \(name)", isPresented: $isExplainingConnect) {
            Button("Cancel", role: .cancel) {}
            Button("Continue") {
                guard let serverURL else { return }
                Task {
                    await sheet.present(serverURL)
                    await load()
                }
            }
        } message: {
            Text("LibreChat opens in a secure sheet. Sign in if asked, open Settings, then Account, and connect \(name) there. Close the sheet when you are done.")
        }
        .alert("Disconnect \(name)?", isPresented: $isConfirmingDisconnect) {
            Button("Cancel", role: .cancel) {}
            Button("Disconnect", role: .destructive) { Task { await disconnect() } }
        } message: {
            Text("Pull requests will no longer be looked up with your account. You can connect it again at any time.")
        }
    }

    @ViewBuilder
    private var statusLabel: some View {
        if isChecking, status == nil {
            Text("Checking connection")
        } else if statusFailed, status?.connected != true {
            Text("Couldn't check the connection").foregroundStyle(.red)
        } else if status?.isUnused == true {
            Text("Not in use")
        } else if status?.connected == true {
            Text("Connected").foregroundStyle(.green)
        } else if isDisconnecting {
            Text("Disconnecting")
        } else {
            Text("Not connected")
        }
    }

    private func load() async {
        advertised = await repository.advertisedPullRequestProvider()
        isChecking = true
        defer { isChecking = false }
        do {
            status = try await repository.pullRequestConnection()
            statusFailed = false
        } catch is CancellationError {
            return
        } catch {
            if error.isUnauthorized { await onUnauthorized() }
            statusFailed = true
        }
    }

    private func disconnect() async {
        isDisconnecting = true
        defer { isDisconnecting = false }
        do {
            try await repository.disconnectPullRequestAccount()
            disconnectFailed = false
            // A disconnect always leaves no grant, whatever the next read says.
            status?.connected = false
        } catch {
            if error.isUnauthorized {
                await onUnauthorized()
                return
            }
            disconnectFailed = true
        }
        // A failed request may still have ended the grant, so ask again either way.
        await load()
    }
}
