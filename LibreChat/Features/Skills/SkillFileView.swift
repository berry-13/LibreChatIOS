import LibreChatDomain
import LibreChatProtocol
import SwiftUI

/// One bundled file: text opens in an editor, saved against the revision
/// that was opened; binary files are listed but not shown.
struct SkillFileView: View {
    let repository: LibreChatRepository
    let skillID: SkillID
    let file: LibreChatSkillFileDTO
    let isEditable: Bool
    let onUnauthorized: @MainActor () async -> Void
    let onSaved: @MainActor () async -> Void

    @State private var original: String?
    @State private var text = ""
    @State private var isBinary = false
    @State private var isSaving = false
    @State private var errorMessage: String?
    /// The revision the shown content was read from or saved as.
    @State private var revision: String?
    @State private var isStale = false
    @State private var isConfirmingDiscard = false
    @Environment(\.dismiss) private var dismiss

    private var hasChanges: Bool { original != nil && text != original }

    var body: some View {
        Group {
            if isBinary {
                ContentUnavailableView(
                    "Not a text file",
                    systemImage: "doc",
                    description: Text("This file cannot be shown as text.")
                )
            } else if original == nil, errorMessage == nil {
                ProgressView()
            } else {
                VStack(spacing: 0) {
                    if let errorMessage {
                        Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.red)
                            .padding()
                    }
                    if isStale {
                        Button("Reload file", systemImage: "arrow.clockwise") {
                            Task { await load(force: true) }
                        }
                        .padding(.bottom)
                    }
                    TextEditor(text: $text)
                        .font(.system(.body, design: .monospaced))
                        .disabled(!isEditable || isSaving)
                        .padding(.horizontal)
                        .accessibilityLabel(file.relativePath)
                }
            }
        }
        .navigationTitle(file.relativePath)
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(hasChanges || isSaving)
        // Settings is a sheet; swiping it away must not bypass the discard check.
        .interactiveDismissDisabled(hasChanges || isSaving)
        .toolbar {
            if hasChanges || isSaving {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { isConfirmingDiscard = true }
                        .disabled(isSaving)
                }
            }
            if isEditable, !isBinary, original != nil {
                ToolbarItem(placement: .confirmationAction) {
                    if isSaving {
                        ProgressView()
                    } else {
                        Button("Save") { Task { await save() } }
                            .disabled(text == original)
                    }
                }
            }
        }
        .confirmationDialog("Discard unsaved changes?", isPresented: $isConfirmingDiscard, titleVisibility: .visible) {
            Button("Discard", role: .destructive) { dismiss() }
        }
        .task { await load() }
    }

    private func load(force: Bool = false) async {
        guard original == nil || force else { return }
        do {
            // The content names its own revision, so a save is checked against
            // exactly what is shown.
            let content = try await repository.skillFileContent(skillID: skillID, relativePath: file.relativePath)
            revision = content.fileId ?? file.fileID
            isStale = false
            errorMessage = nil
            isBinary = content.isBinary || content.content == nil
            original = content.content ?? ""
            text = original ?? ""
        } catch {
            await handle(error, fallback: "This file could not be loaded.")
        }
    }

    private func save() async {
        isSaving = true
        defer { isSaving = false }
        errorMessage = nil
        do {
            let saved = try await repository.saveSkillFile(skillID: skillID, file: file, revision: revision, text: text)
            original = text
            if let saved {
                revision = saved
            } else {
                // Without the new revision, read back what was stored with its own.
                await load(force: true)
            }
            await onSaved()
        } catch {
            await handle(error, fallback: "The file could not be saved.")
        }
    }

    private func handle(_ error: Error, fallback: String) async {
        if error.isUnauthorized {
            await onUnauthorized()
        } else if case let LibreChatProtocolError.httpStatus(409, message, _) = error {
            isStale = message == "SKILL_FILE_CONFLICT"
            errorMessage = isStale
                ? "This file changed since you opened it. Reload to get the latest version; your edits here will be replaced."
                : (message ?? fallback)
        } else if case let LibreChatProtocolError.httpStatus(_, message?, _) = error {
            errorMessage = message
        } else {
            errorMessage = fallback
        }
    }
}
