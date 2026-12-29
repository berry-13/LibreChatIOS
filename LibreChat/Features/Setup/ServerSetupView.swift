import LibreChatProtocol
import SwiftUI
import UIKit

struct ServerSetupView: View {
    let model: AppModel
    var switching = false

    @Environment(\.dismiss) private var dismiss
    @State private var serverAddress = ""
    @State private var errorMessage: String?
    @State private var errorAnnouncementState = AccessibilityAnnouncementState()

    private var canConnect: Bool {
        !model.isWorking && !serverAddress.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        NavigationStack {
            Form {
                if switching, let current = model.selectedServer {
                    Section("Current server") {
                        Text(current.displayName)
                    }
                }

                let profiles = model.profiles.filter { !switching || $0.id != model.selectedServer?.id }
                if !profiles.isEmpty {
                    Section("Saved servers") {
                        ForEach(profiles) { profile in
                            Button {
                                Task {
                                    await model.select(profile: profile)
                                    if switching { dismiss() }
                                }
                            } label: {
                                Label(profile.displayName, systemImage: "server.rack")
                            }
                            .disabled(model.isWorking)
                        }
                    }
                }

                Section {
                    TextField("chat.example.com", text: $serverAddress)
                        .textContentType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                        .submitLabel(.continue)
                        .onSubmit(connect)
                        .accessibilityIdentifier(switching ? "server-change-address" : "server-address")

                    if let errorMessage {
                        ProblemLabel(errorMessage)
                            .fixedSize(horizontal: false, vertical: true)
                            .id("problem")
                    }
                } header: {
                    Text(switching ? "Switch server" : "Server address")
                } footer: {
                    Text("Enter the HTTPS address of your LibreChat server. Localhost also supports HTTP.")
                }
            }
            .scrollDismissesKeyboard(.interactively)
            .scrollsToProblem(errorMessage)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if !switching {
                    MainActionBar(
                        title: model.isWorking ? "Checking…" : "Continue", isWorking: model.isWorking,
                        page: Color(uiColor: .systemGroupedBackground), action: connect
                    )
                        .disabled(!canConnect)
                        .accessibilityIdentifier("connect-server")
                }
            }
            .navigationTitle(switching ? "Server" : "Connect LibreChat")
            .navigationBarTitleDisplayMode(switching ? .inline : .large)
            .toolbar {
                if switching {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") { dismiss() }
                            .disabled(model.isWorking)
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button(model.isWorking ? "Checking…" : "Continue", action: connect)
                            .disabled(!canConnect)
                            .accessibilityIdentifier("connect-server")
                    }
                }
            }
        }
        .interactiveDismissDisabled(switching && model.isWorking)
        .onAppear {
            guard serverAddress.isEmpty else { return }
            if switching {
                serverAddress = model.selectedServer?.baseURL.absoluteString ?? ""
                return
            }
            #if DEBUG
            serverAddress = ProcessInfo.processInfo.environment["E2E_SERVER"] ?? ""
            if ProcessInfo.processInfo.environment["E2E_AUTOLOGIN"] == "1" { connect() }
            #endif
        }
        .onChange(of: errorMessage) { _, message in
            if let announcement = errorAnnouncementState.announcement(for: message) {
                UIAccessibility.post(notification: .announcement, argument: announcement)
            }
        }
    }

    private func connect() {
        guard canConnect else { return }
        errorMessage = nil
        Task {
            do {
                try await model.connect(to: serverAddress)
                if switching { dismiss() }
            } catch let LibreChatProtocolError.httpStatus(_, message, _)
                where message?.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("<") == true {
                errorMessage = "Could not reach LibreChat. Check the server address and try again."
            } catch LibreChatProtocolError.httpStatus(404, _, _) {
                errorMessage = "This address answered, but it does not look like a LibreChat server."
            } catch {
                errorMessage = error.userFacingMessage
            }
        }
    }
}
