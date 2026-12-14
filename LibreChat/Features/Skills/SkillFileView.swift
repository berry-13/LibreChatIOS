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
        .toolbar {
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
        .task { await load() }
    }

    private func load() async {
        guard original == nil else { return }
        do {
            let content = try await repository.skillFileContent(skillID: skillID, relativePath: file.relativePath)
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
            try await repository.saveSkillFile(skillID: skillID, file: file, text: text)
            original = text
            await onSaved()
        } catch {
            await handle(error, fallback: "The file could not be saved.")
        }
    }

    private func handle(_ error: Error, fallback: String) async {
        if error.isUnauthorized {
            await onUnauthorized()
        } else if case let LibreChatProtocolError.httpStatus(409, message, _) = error {
            errorMessage = message == "SKILL_FILE_CONFLICT"
                ? "This file changed since you opened it. Go back and open it again."
                : (message ?? fallback)
        } else if case let LibreChatProtocolError.httpStatus(_, message?, _) = error {
            errorMessage = message
        } else {
            errorMessage = fallback
        }
    }
}
