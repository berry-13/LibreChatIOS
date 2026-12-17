import SwiftUI

extension ChatView {
    var hasResponseActions: Bool {
        model.isStreaming && !model.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    @ViewBuilder
    var composerMenuActions: some View {
        if hasResponseActions {
            Section {
                if model.canGuideCurrentResponse {
                    Button("Guide current response", systemImage: "arrow.turn.down.right") {
                        generationSteerSelection = model.generationSteerSelection()
                    }
                    .accessibilityIdentifier("guide-current-response")
                }
                Button("Queue as next message", systemImage: "text.append") {
                    model.queueDraftFollowUp()
                }
                .disabled(!model.canQueueFollowUp)
                .accessibilityHint(model.followUpQueueDisabledReason ?? "Send after the current response finishes.")
                .accessibilityIdentifier("queue-follow-up")
            }
        }

        Section {
            Button("Photos", systemImage: "photo") { isPickingPhoto = true }
                .accessibilityIdentifier("attach-photo")

            Button {
                requestCameraCapture()
            } label: {
                Label("Camera", systemImage: "camera")
            }
            .accessibilityHint("Take a new photo and prepare it for this chat.")
            .accessibilityIdentifier("attach-camera")

            Button {
                isImportingFile = true
            } label: {
                Label("Files", systemImage: "paperclip")
            }
            .accessibilityHint("Choose a file to include with your next request.")
            .accessibilityIdentifier("attach-file")

            Button {
                fileCatalogPresentation = FileCatalogPickerPresentation()
            } label: {
                Label("Your files", systemImage: "folder")
            }
            .accessibilityHint("Choose a file you already uploaded to include with your next request.")
            .accessibilityIdentifier("attach-existing-file")

            if sharePointContext != nil {
                Button("SharePoint and OneDrive", systemImage: "cloud") { showingSharePoint = true }
                    .accessibilityIdentifier("attach-sharepoint")
            }
        }
        .disabled(!model.canStageAttachments)

        Section {
            if canUseSkills() || !model.selectedSkillNames.isEmpty {
                Button {
                    skillPickerPresentation = SkillPickerPresentation()
                } label: {
                    Label("Skills", systemImage: "sparkles")
                }
                .disabled(!model.canPresentSkills)
                .accessibilityLabel("Choose Skills")
                .accessibilityValue(
                    model.selectedSkillNames.isEmpty
                        ? "None selected"
                        : "\(model.selectedSkillNames.count) selected"
                )
                .accessibilityHint(
                    model.canPresentSkills
                        ? "Choose up to 10 account and model-authorized Skills for this message."
                        : model.skillSelectionDisabledReason
                            ?? "Skills are unavailable until this chat is ready to send."
                )
                .accessibilityIdentifier("skill-picker-button")
            }

            if canUsePrompts() {
                Button {
                    promptLibraryPresentation = PromptLibraryPresentation()
                } label: {
                    Label("Prompt Library", systemImage: "text.quote")
                }
                .disabled(!model.canEditDraft)
                .accessibilityLabel("Open prompt library")
                .accessibilityHint("Choose and review a prompt to insert into your editable draft.")
                .accessibilityIdentifier("prompt-library-button")
            }
        }
    }
}
