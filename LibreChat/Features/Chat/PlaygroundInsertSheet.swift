import LibreChatDomain
import LibreChatProtocol
import SwiftUI

/// The message a playground insert goes after.
struct PlaygroundInsertSelection: Identifiable {
    let parentMessageID: MessageID
    var id: String { parentMessageID.rawValue }
}

/// Writes a user or assistant message into the history after the chosen
/// message, as the web's playground editor does. Nothing is generated: the
/// text is saved as written, and the chosen message's replies follow it.
struct PlaygroundInsertSheet: View {
    let conversationID: ConversationID
    let parentMessageID: MessageID
    /// Who an assistant message is from: the chat's current model or agent.
    let selection: PlaygroundInsertDTO.Selection?
    let repository: LibreChatRepository
    let onUnauthorized: @MainActor () async -> Void
    let onSaved: @MainActor () async -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var role: PlaygroundInsertDTO.Role = .user
    @State private var text = ""
    @State private var isSaving = false
    @State private var errorMessage: String?
    @State private var isConfirmingDiscard = false

    var body: some View {
        NavigationStack {
            Form {
                Picker("Role", selection: $role) {
                    Text("User").tag(PlaygroundInsertDTO.Role.user)
                    if selection != nil {
                        Text("Assistant").tag(PlaygroundInsertDTO.Role.assistant)
                    }
                }
                .pickerStyle(.segmented)

                Section {
                    TextEditor(text: $text)
                        .frame(minHeight: 160)
                        .accessibilityLabel("Message")
                } footer: {
                    Text("Saved as written; no response is generated.")
                }

                if let errorMessage {
                    Section {
                        Label(errorMessage, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red)
                    }
                }
            }
            .navigationTitle("Add message")
            .navigationBarTitleDisplayMode(.inline)
            .interactiveDismissDisabled(isSaving || !trimmed.isEmpty)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        if trimmed.isEmpty { dismiss() } else { isConfirmingDiscard = true }
                    }
                    .disabled(isSaving)
                }
                ToolbarItem(placement: .confirmationAction) {
                    if isSaving {
                        ProgressView()
                    } else {
                        Button("Save") { Task { await save() } }
                            .disabled(trimmed.isEmpty)
                    }
                }
            }
            .confirmationDialog(
                "Discard unsaved changes?",
                isPresented: $isConfirmingDiscard,
                titleVisibility: .visible
            ) {
                Button("Discard", role: .destructive) { dismiss() }
            }
        }
    }

    private var trimmed: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func save() async {
        isSaving = true
        defer { isSaving = false }
        errorMessage = nil
        do {
            // The insert names the revision it was written against, read now
            // so a change made elsewhere since is refused, not overwritten.
            let state = try await repository.playgroundState(conversationID: conversationID)
            if let reason = state.reason {
                errorMessage = PlaygroundRefusal.message(for: reason)
                return
            }
            if state.covered.contains(parentMessageID.rawValue) {
                errorMessage = PlaygroundRefusal.message(for: "compaction_history_locked")
                return
            }
            _ = try await repository.insertPlaygroundMessage(
                PlaygroundInsertDTO(
                    revision: state.revision,
                    role: role,
                    text: trimmed,
                    selection: selection,
                    parentMessageID: parentMessageID
                ),
                conversationID: conversationID
            )
            await onSaved()
            dismiss()
        } catch LibreChatProtocolError.unauthorized {
            await onUnauthorized()
        } catch let LibreChatProtocolError.generationConflict(details) {
            errorMessage = PlaygroundRefusal.message(for: details.code)
        } catch {
            errorMessage = PlaygroundRefusal.message(for: nil)
        }
    }
}
