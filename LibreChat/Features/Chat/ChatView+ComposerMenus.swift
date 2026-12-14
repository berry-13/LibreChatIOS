import DesignKit
import LibreChatDomain
import PhotosUI
import SwiftUI
import UIKit

extension ChatView {
    /// Bottom-left anchored card with every pre-send affordance, opened by
    /// the composer's "+".
    func closeSendActionsMenu() {
        isHoldingForSendActions = false
        withAnimation(.snappy(duration: 0.16)) {
            isShowingSendActionsMenu = false
        }
    }

    /// Hold-to-send menu: the two send modes over a running response
    /// (guide it now, or queue the draft for after it finishes) appear only
    /// while the composer has text, matching ChatGPT's hold-the-send menu.
    func showSendActionsMenu() {
        let hasDraft = !model.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        guard hasDraft, model.canGuideCurrentResponse || model.isStreaming else { return }
        // The button under this gesture fires on release; flag the guard in
        // the send/stop actions so opening the menu never also stops or sends.
        isHoldingForSendActions = true
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        isShowingAttachmentMenu = false
        withAnimation(.snappy(duration: 0.2)) {
            isShowingSendActionsMenu = true
        }
    }

    /// ChatGPT-style hold-the-send card: right-anchored rows with trailing
    /// dot indicators and a close circle underneath.
    var sendActionsMenuCard: some View {
        VStack(alignment: .trailing, spacing: 14) {
            VStack(alignment: .trailing, spacing: 0) {
                if model.canGuideCurrentResponse {
                    Button {
                        closeSendActionsMenu()
                        generationSteerSelection = model.generationSteerSelection()
                    } label: {
                        sendActionsMenuRow("Guide current response")
                    }
                    .accessibilityHint("Adds a direction to the exact response currently being generated")
                    .accessibilityIdentifier("guide-current-response")

                    if model.canQueueFollowUp {
                        Divider()
                            .padding(.leading, 18)
                    }
                }

                if model.isStreaming {
                    Button {
                        closeSendActionsMenu()
                        model.queueDraftFollowUp()
                    } label: {
                        sendActionsMenuRow("Queue as next message")
                    }
                    .disabled(!model.canQueueFollowUp)
                    .accessibilityHint(
                        model.followUpQueueDisabledReason
                            ?? "Saves this text locally and sends it once after the current response completes cleanly"
                    )
                    .accessibilityIdentifier("queue-follow-up")
                }
            }
            .background(
                Color(uiColor: .systemBackground).opacity(0.94),
                in: RoundedRectangle(cornerRadius: 28, style: .continuous)
            )
            .adaptiveInteractiveGlass(in: RoundedRectangle(cornerRadius: 28, style: .continuous))
            .shadow(color: .black.opacity(0.28), radius: 22, y: 8)

            Button {
                closeSendActionsMenu()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.primary)
                    .frame(width: 38, height: 38)
                    .background(Color.secondary.opacity(0.24), in: Circle())
                    .contentShape(Circle())
            }
            .accessibilityLabel("Close menu")
            .accessibilityIdentifier("close-send-actions")
        }
    }

    private func sendActionsMenuRow(_ title: String) -> some View {
        HStack(spacing: 12) {
            Text(title)
                .font(.system(size: 17))
                .foregroundStyle(.primary)
                .multilineTextAlignment(.trailing)
            Circle()
                .fill(Color.secondary)
                .frame(width: 9, height: 9)
        }
        .padding(.leading, 18)
        .padding(.trailing, 16)
        .frame(minHeight: 52)
        .contentShape(Rectangle())
    }

    var attachmentMenuCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            PhotosPicker(selection: $photoItem, matching: .images) {
                Self.composerMenuRow("photo", "Photos")
            }
            .accessibilityLabel("Attach photo")
            .accessibilityHint("Choose a photo to include with your next request.")
            .accessibilityIdentifier("attach-photo")

            composerMenuDivider

            Button {
                requestCameraCapture()
            } label: {
                Self.composerMenuRow("camera", "Camera")
            }
            .accessibilityHint("Take a new photo and prepare it for this chat.")
            .accessibilityIdentifier("attach-camera")

            composerMenuDivider

            Button {
                isImportingFile = true
            } label: {
                Self.composerMenuRow("paperclip", "Files")
            }
            .accessibilityHint("Choose a file to include with your next request.")
            .accessibilityIdentifier("attach-file")

            composerMenuDivider

            Button {
                isShowingAttachmentMenu = false
                fileCatalogPresentation = FileCatalogPickerPresentation()
            } label: {
                Self.composerMenuRow("folder", "Your files")
            }
            .accessibilityHint("Choose a file you already uploaded to include with your next request.")
            .accessibilityIdentifier("attach-existing-file")

            if canUseSkills() || !model.selectedSkillNames.isEmpty {
                composerMenuDivider
                Button {
                    skillPickerPresentation = SkillPickerPresentation()
                } label: {
                    Self.composerMenuRow("sparkles", "Skills")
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
                composerMenuDivider
                Button {
                    promptLibraryPresentation = PromptLibraryPresentation()
                } label: {
                    Self.composerMenuRow("text.quote", "Prompt Library")
                }
                .disabled(!model.canEditDraft)
                .accessibilityLabel("Open prompt library")
                .accessibilityHint("Choose and review a prompt to insert into your editable draft.")
                .accessibilityIdentifier("prompt-library-button")
            }
        }
        .padding(8)
        .frame(minWidth: 248, alignment: .leading)
        .background(
            Color(uiColor: .systemBackground).opacity(0.94),
            in: RoundedRectangle(cornerRadius: 24, style: .continuous)
        )
        .adaptiveInteractiveGlass(in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .shadow(color: .black.opacity(0.28), radius: 22, y: 8)
    }

    /// ChatGPT-style + menu row: a circular filled icon chip next to a plain
    /// label.
    private nonisolated static func composerMenuRow(_ icon: String, _ title: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(.primary)
                .frame(width: 34, height: 34)
                .background(Color.secondary.opacity(0.24), in: Circle())
            Text(title)
                .font(.system(size: 16))
                .foregroundStyle(.primary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .multilineTextAlignment(.leading)
        }
        .padding(.leading, 4)
        .frame(minHeight: 44)
        .contentShape(Rectangle())
    }

    @MainActor
    private var composerMenuDivider: some View {
        Divider().padding(.leading, 50)
    }
}
