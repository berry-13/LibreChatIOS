import LibreChatDomain
import SwiftUI

struct PresetCreationView: View {
    let target: ChatTargetOption
    let save: @MainActor (String, String?) async throws -> PresetCreationOutcome
    let saved: @MainActor (ChatPreset) -> Void
    let refreshAfterUnknown: @MainActor () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var draft = PresetCreationDraft()
    @State private var isSaving = false
    @State private var isOutcomeUnknown = false
    @State private var errorMessage: String?
    @State private var announcementState = AccessibilityAnnouncementState()

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Name", text: $draft.title)
                        .textInputAutocapitalization(.sentences)
                        .accessibilityIdentifier("preset-create-title")
                    LabeledContent("Model or agent", value: target.label)
                } header: {
                    Text("Preset")
                } footer: {
                    Text("Only this reviewed model or agent is saved. Files, tools, sampling controls, and hidden provider settings are not copied.")
                }

                Section {
                    TextEditor(text: $draft.promptPrefix)
                        .frame(minHeight: 150)
                        .accessibilityIdentifier("preset-create-instructions")
                } header: {
                    Text("Instructions")
                } footer: {
                    Text("Optional instructions are stored privately on this LibreChat server and applied when you start a chat from the preset.")
                }

                if (!draft.title.isEmpty || !draft.promptPrefix.isEmpty),
                   let validationMessage = draft.validationMessage {
                    Section {
                        Label(validationMessage, systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.orange)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }

                if let errorMessage {
                    Section {
                        Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.red)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("preset-create-error")
                        if isOutcomeUnknown {
                            Button("Close and refresh saved presets") {
                                refreshAfterUnknown()
                                dismiss()
                            }
                            .accessibilityIdentifier("preset-create-refresh-after-unknown")
                        }
                    }
                }

                if isSaving {
                    Section {
                        HStack(spacing: 12) {
                            ProgressView()
                            Text("Saving preset…")
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
            }
            .navigationTitle("Save preset")
            .navigationBarTitleDisplayMode(.inline)
            .accessibilityIdentifier("preset-create-sheet")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(isOutcomeUnknown ? "Close" : "Cancel") {
                        if isOutcomeUnknown { refreshAfterUnknown() }
                        dismiss()
                    }
                        .disabled(isSaving)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { submit() }
                        .disabled(isSaving || isOutcomeUnknown || !draft.canSave)
                        .accessibilityIdentifier("preset-create-save")
                }
            }
        }
        .interactiveDismissDisabled(isSaving || isOutcomeUnknown)
        .onChange(of: errorMessage) { _, value in
            if let announcement = announcementState.announcement(for: value) {
                UIAccessibility.post(notification: .announcement, argument: announcement)
            }
        }
    }

    private func submit() {
        guard !isSaving, !isOutcomeUnknown, draft.canSave else { return }
        isSaving = true
        errorMessage = nil
        Task {
            do {
                let outcome = try await save(draft.normalizedTitle, draft.normalizedPromptPrefix)
                isSaving = false
                switch outcome {
                case let .confirmed(preset):
                    saved(preset)
                    dismiss()
                case .outcomeUnknown:
                    isOutcomeUnknown = true
                    errorMessage = "LibreChat may have saved this preset. Refresh the preset list before trying again."
                }
            } catch {
                isSaving = false
                errorMessage = error.userFacingMessage
            }
        }
    }
}
