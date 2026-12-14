import LibreChatDomain
import SwiftUI

/// Renames the account (`PATCH /api/user/name`).
struct DisplayNameEditor: View {
    let appModel: AppModel

    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var isSaving = false
    @State private var errorMessage: String?

    init(appModel: AppModel, currentName: String) {
        self.appModel = appModel
        _name = State(initialValue: currentName)
    }

    var body: some View {
        Form {
            Section {
                TextField("Name", text: $name)
                    .textContentType(.name)
                    .submitLabel(.done)
                    .onSubmit(save)
            } footer: {
                Text(DisplayName.requirement)
            }
            if let errorMessage {
                Section { Label(errorMessage, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red) }
            }
        }
        .navigationTitle("Name")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                if isSaving {
                    ProgressView()
                } else {
                    Button("Save", action: save).disabled(DisplayName.normalized(name) == nil)
                }
            }
        }
    }

    private func save() {
        guard !isSaving, DisplayName.normalized(name) != nil else { return }
        isSaving = true
        errorMessage = nil
        Task {
            defer { isSaving = false }
            do {
                try await appModel.updateDisplayName(name)
                dismiss()
            } catch {
                errorMessage = error.userFacingMessage
            }
        }
    }
}

/// Requests an email change. The server sends a verification link to the
/// new address, and the change completes when that link is opened.
struct EmailChangeSheet: View {
    let appModel: AppModel
    let currentEmail: String

    @Environment(\.dismiss) private var dismiss
    @State private var newEmail = ""
    @State private var currentPassword = ""
    @State private var isSending = false
    /// The address the link went to, fixed at submission.
    @State private var sentTo: String?
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            Form {
                if let sentTo {
                    Section {
                        Label("Check \(sentTo) for a verification link.", systemImage: "envelope.badge")
                    } footer: {
                        Text("Your email address changes after you open the link.")
                    }
                } else {
                    Section {
                        TextField("New email address", text: $newEmail)
                            .disabled(isSending)
                            .textContentType(.emailAddress)
                            .keyboardType(.emailAddress)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                        SecureField("Current password", text: $currentPassword)
                            .disabled(isSending)
                            .textContentType(.password)
                    } footer: {
                        Text("The change completes only after you open the verification link sent to the new address.")
                    }
                    if let errorMessage {
                        Section { Label(errorMessage, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red) }
                    }
                }
            }
            .navigationTitle("Change email address")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if sentTo != nil {
                    ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
                } else {
                    ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                    ToolbarItem(placement: .confirmationAction) {
                        if isSending {
                            ProgressView()
                        } else {
                            Button("Send link", action: send).disabled(!canSend)
                        }
                    }
                }
            }
        }
        .interactiveDismissDisabled(isSending)
    }

    private var canSend: Bool {
        !newEmail.trimmingCharacters(in: .whitespaces).isEmpty && !currentPassword.isEmpty
    }

    private func send() {
        guard canSend, !isSending else { return }
        errorMessage = nil
        let trimmed = newEmail.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.lowercased() != currentEmail.trimmingCharacters(in: .whitespaces).lowercased() else {
            errorMessage = "The new email address must be different from your current email."
            return
        }
        isSending = true
        Task {
            defer { isSending = false }
            do {
                try await appModel.requestEmailChange(newEmail: trimmed, currentPassword: currentPassword)
                currentPassword = ""
                sentTo = trimmed
            } catch {
                errorMessage = error.userFacingMessage
            }
        }
    }
}
