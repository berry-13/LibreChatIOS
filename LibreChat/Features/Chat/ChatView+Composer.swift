import ImageIO
import AVFoundation
import DesignKit
import LibreChatDomain
import SwiftUI
import UIKit

struct ComparisonStatus: View {
    let name: String
    @Binding var keep: Bool
    let remove: () -> Void

    var body: some View {
        HStack {
            VStack(alignment: .leading) {
                Text("Compare with \(name)").font(.subheadline.weight(.medium))
                Toggle("Keep comparing", isOn: $keep)
                    .font(.subheadline)
                Text(keep
                    ? "Both targets receive each new message, files and chat history while this chat is open."
                    : "Both targets receive your next message, files and chat history.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Button(action: remove) {
                Image(systemName: "xmark.circle.fill")
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("Remove comparison")
        }
        .padding(8)
    }
}

extension ChatView {
    @ViewBuilder
    private var comparisonStatus: some View {
        if model.isStreaming, model.runningComparison != nil || model.comparison != nil {
            ProgressView("Comparing answers")
                .controlSize(.small)
        } else if let comparison = model.comparison {
            ComparisonStatus(name: comparison.label, keep: $model.keepsComparing) {
                model.comparison = nil
            }
            .disabled(model.isStreaming)
        }
    }

    // MARK: - Composer

    /// The segmented composer surface: attachment and Skills chips ride in
    /// their own glass segments above the input row; the "+" opens the
    /// bottom-left anchored attachment card instead of an inline menu.
    var composer: some View {
        VStack(spacing: 8) {
            comparisonStatus
            SharedDraftBanner(model: model, server: serverBaseURL, user: promptUserName)
            ReadAloudBar(
                model: readAloudModel,
                onChooseVoice: {
                    readAloudVoicePresentation = ReadAloudVoicePickerPresentation()
                }
            )

            if let disabledReason = model.generationDisabledReason {
                Label(disabledReason, systemImage: "info.circle")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityIdentifier("generation-compatibility-warning")
            }

            if let uploadStatusMessage = model.uploadStatusMessage {
                Label(uploadStatusMessage, systemImage: "paperclip")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityIdentifier("attachment-status")
            }

            if let errorMessage = model.errorMessage {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                    Text(errorMessage).frame(maxWidth: .infinity, alignment: .leading)
                    if model.generationSnapshot?.state.isTerminal == false, !model.isStreaming {
                        Button("Resume") { model.retryRecovery() }
                    }
                    Button { model.errorMessage = nil } label: { Image(systemName: "xmark") }
                        .accessibilityLabel("Dismiss error")
                }
                .font(.caption)
                .foregroundStyle(.red)
                .padding(.horizontal, 6)
            }

            if let snapshot = model.generationSnapshot {
                PendingSteerStrip(
                    steers: snapshot.pendingSteers,
                    isBusy: model.isSteeringMutationInProgress,
                    cancel: { model.cancelPendingSteer($0) },
                    arm: { model.armPendingSteer($0) }
                )
            }

            RecoverableSteerStrip(
                batches: model.recoverableSteerBatches,
                isBusy: model.isFollowUpMutationInProgress,
                canQueue: { model.canQueueRecoverableSteer($0, from: $1) },
                queue: { model.queueRecoverableSteer($0, from: $1) },
                discard: { model.discardRecoverableSteer($0, from: $1) }
            )

            // The queued message hugs the composer: the strip is the last
            // chrome above the pill so a waiting message reads as part of
            // the send surface, with its X cancel sitting in the send slot.
            ServerQueueStrip(
                turns: model.serverQueuedTurns,
                cancel: { model.cancelServerQueuedTurn($0) }
            )

            FollowUpQueueStrip(
                items: model.activeFollowUpItems,
                isBusy: model.isFollowUpMutationInProgress,
                canRetry: { model.canRetryQueuedFollowUp($0) },
                retry: { model.retryQueuedFollowUp($0) },
                remove: { model.removeQueuedFollowUp($0) }
            )

            VStack(spacing: 8) {
                if !model.uploads.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack {
                            ForEach(model.uploads) { upload in
                                UploadChip(
                                    upload: upload,
                                    cancel: { model.cancelUpload(upload) },
                                    retry: { model.retryUpload(upload) },
                                    reconcile: { model.reconcileUpload(upload) }
                                )
                            }
                        }
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
                    .composerChrome(in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                    .accessibilityLabel("Attachments")
                }

                if !model.selectedSkillNames.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(model.selectedSkillNames, id: \.self) { name in
                                Button {
                                    model.removeSelectedSkill(named: name)
                                } label: {
                                    Label(name, systemImage: "xmark")
                                        .font(.caption.weight(.medium))
                                        .padding(.horizontal, 10)
                                        .frame(minHeight: 44)
                                }
                                .buttonStyle(.bordered)
                                .accessibilityLabel("Remove \(name) Skill")
                            }
                        }
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
                    .composerChrome(in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                    .accessibilityLabel("Selected Skills")
                    .accessibilityIdentifier("selected-skills")
                }

                // ChatGPT-native two-row composer: the draft sits on its own
                // row, and the control row (plus, dictation, send/stop) runs
                // underneath inside the same rounded field.
                VStack(alignment: .leading, spacing: 0) {
                    let skillsAvailable = canUseSkills() || !model.selectedSkillNames.isEmpty
                    let promptsAvailable = canUsePrompts()

                    TextField("Message", text: $model.draft, axis: .vertical)
                        .lineLimit(1...(needsCompactComposer ? 2 : 8))
                        .textFieldStyle(.plain)
                        .focused($isComposerFocused)
                        .onChange(of: model.draft) { model.draftChanged() }
                        .disabled(!model.canEditDraft)
                        .padding(.horizontal, 14)
                        .padding(.top, 12)
                        .padding(.bottom, 2)
                        .accessibilityIdentifier("composer-draft")

                    HStack(alignment: .center, spacing: 2) {
                        Menu {
                            composerMenuActions
                        } label: {
                            Image(systemName: "plus")
                                .font(.system(size: 23, weight: .regular))
                                .foregroundStyle(.primary)
                                .frame(width: 44, height: 44)
                                .contentShape(Rectangle())
                        }
                        .disabled(
                            !(hasResponseActions || model.canStageAttachments
                                || (skillsAvailable && model.canPresentSkills)
                                || (promptsAvailable && model.canEditDraft))
                        )
                        .accessibilityLabel("Message actions")
                        .accessibilityHint(
                            "Add content or manage a running response."
                        )
                        .accessibilityIdentifier("attachment-menu")

                        if let setting = model.thinkingSetting {
                            ThinkingLevelControl(
                                setting: setting,
                                value: model.displayedReasoning,
                                isDisabled: !model.canEditDraft
                            ) { model.pendingReasoning = $0 }
                        }

                        CodeWorkspaceControl(
                            workspace: model.codeWorkspace,
                            isDisabled: isOffline()
                        ) { isShowingCodeWorkspace = true }

                        CodeApprovalControl(
                            state: model.codeApproval,
                            isDisabled: isOffline()
                        ) { model.selectCodeApprovalMode($0) }

                        Spacer()

                        contextUsageControl

                        if canUseVoiceDictation() {
                            composerDictationButton
                        }

                        ZStack {
                            switch composerTrailingState {
                            case .stop:
                                composerStopButton
                            case .send:
                                composerSendButton
                            case .cancelQueued:
                                composerCancelQueuedButton
                            }
                        }
                        .frame(width: 44, height: 44)
                        .animation(
                            reduceMotion ? nil : .smooth(duration: 0.18),
                            value: composerTrailingState
                        )
                    }
                    .padding(.leading, 8)
                    .padding(.trailing, 6)
                    .padding(.bottom, 6)
                }
                .composerChrome(in: RoundedRectangle(cornerRadius: 28, style: .continuous))
            }
        }
        // Queue churn (a message queued, drained, or cancelled) animates as
        // one motion so the composer never jumps; the send-slot symbol swap
        // is animated by the control's own scoped animation.
        .animation(
            reduceMotion ? nil : .snappy(duration: 0.22),
            value: model.activeFollowUpItems.map(\.id)
        )
        .padding(.horizontal, 12)
        .padding(.top, 8)
        .padding(.bottom, 6)
        .background {
            if model.comparison != nil || model.runningComparison != nil {
                Color(uiColor: .systemBackground)
            }
        }
    }

    // MARK: - Composer trailing state

    /// The right-hand filled circle is always present at a fixed 44pt slot:
    /// solid gray while a send isn't possible yet (empty draft, routing not
    /// ready), pure black/white when ready, stop while generating, and an X
    /// while a message waits in the follow-up queue, so normal, queued, and
    /// generating states swap symbols in place without resizing the control
    /// row.
    private enum ComposerTrailingState: Equatable {
        case stop
        case send
        case cancelQueued
    }

    private var composerTrailingState: ComposerTrailingState {
        if model.isStreaming || model.isStopping { return .stop }
        if nextQueuedFollowUpItem != nil { return .cancelQueued }
        return .send
    }

    /// The front of the queue: the queued message the X control cancels.
    private var nextQueuedFollowUpItem: FollowUpQueueItem? {
        model.activeFollowUpItems.first { item in
            if case .queued = item.state { return true }
            return false
        }
    }

    private var composerSendButton: some View {
        let canSubmit = model.canSend && !model.isSteeringMutationInProgress
        // Enabled is pure black/white (never a tinted or translucent fill);
        // the not-ready state is a solid gray circle that stays clearly
        // visible in both appearances.
        let sendFill = colorScheme == .dark ? Color.white : Color.black
        let sendGlyph = colorScheme == .dark ? Color.black : Color.white
        return Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            model.send()
        } label: {
            Image(systemName: "arrow.up")
                .font(.system(size: 17, weight: .bold))
                .foregroundStyle(canSubmit ? sendGlyph : Color(uiColor: .systemBackground))
                .frame(width: 38, height: 38)
                .background(
                    canSubmit ? sendFill : Color.secondary,
                    in: Circle()
                )
                .frame(width: 44, height: 44)
                .contentShape(Circle())
        }
        .buttonStyle(SendButtonStyle(reduceMotion: reduceMotion))
        .disabled(!canSubmit)
        .accessibilityLabel("Send message")
        .accessibilityHint(model.generationDisabledReason ?? "Send the message and its attachments.")
        .accessibilityIdentifier("composer-send")
        .transition(reduceMotion ? .opacity : .scale(scale: 0.7, anchor: .center).combined(with: .opacity))
    }

    private var composerStopButton: some View {
        Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            model.stop()
        } label: {
            Image(systemName: model.isStopping ? "hourglass" : "stop.fill")
                .font(.system(size: 17, weight: .bold))
                .foregroundStyle(colorScheme == .dark ? Color.black : Color.white)
                .frame(width: 38, height: 38)
                .background(colorScheme == .dark ? Color.white : Color.black, in: Circle())
                .frame(width: 44, height: 44)
                .contentShape(Circle())
        }
        .buttonStyle(SendButtonStyle(reduceMotion: reduceMotion))
        .disabled(model.isStopping || model.isSteeringMutationInProgress)
        .accessibilityLabel(model.isStopping ? "Stopping response" : "Stop response")
        .accessibilityHint("Stop the current response.")
        .accessibilityIdentifier("composer-send")
        .transition(reduceMotion ? .opacity : .scale(scale: 0.7, anchor: .center).combined(with: .opacity))
    }

    /// Cancels the queued message from the send slot, like ChatGPT's X while
    /// a next message waits. Same filled-circle visual language as stop.
    private var composerCancelQueuedButton: some View {
        Button {
            guard let item = nextQueuedFollowUpItem else { return }
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            model.removeQueuedFollowUp(item)
        } label: {
            Image(systemName: "xmark")
                .font(.system(size: 15, weight: .bold))
                .foregroundStyle(colorScheme == .dark ? Color.black : Color.white)
                .frame(width: 38, height: 38)
                .background(colorScheme == .dark ? Color.white : Color.black, in: Circle())
                .frame(width: 44, height: 44)
                .contentShape(Circle())
        }
        .buttonStyle(SendButtonStyle(reduceMotion: reduceMotion))
        .disabled(model.isFollowUpMutationInProgress)
        .accessibilityLabel("Cancel next queued message")
        .accessibilityHint("Removes the message waiting at the front of the queue.")
        .accessibilityIdentifier("composer-cancel-queued")
        .transition(reduceMotion ? .opacity : .scale(scale: 0.7, anchor: .center).combined(with: .opacity))
    }

    private var composerDictationButton: some View {
        Button {
            Task {
                await readAloudModel.stop()
                dictationPresentation = VoiceDictationPresentation()
            }
        } label: {
            Image(systemName: "mic")
                .font(.system(size: 19, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(width: 40, height: 40)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!model.canEditDraft)
        .accessibilityLabel("Dictate message")
        .accessibilityHint("Records temporary audio for this LibreChat server to transcribe into an editable draft.")
        .accessibilityIdentifier("voice-dictation-button")
    }

    // MARK: - Camera

    func requestCameraCapture() {
        guard UIImagePickerController.isSourceTypeAvailable(.camera) else {
            cameraAccessIssue = CameraCaptureAccessIssue(kind: .unavailable)
            return
        }
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            cameraPresentation = CameraCapturePresentation()
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { granted in
                Task { @MainActor in
                    if granted {
                        cameraPresentation = CameraCapturePresentation()
                    } else {
                        cameraAccessIssue = CameraCaptureAccessIssue(kind: .denied)
                    }
                }
            }
        case .denied:
            cameraAccessIssue = CameraCaptureAccessIssue(kind: .denied)
        case .restricted:
            cameraAccessIssue = CameraCaptureAccessIssue(kind: .restricted)
        @unknown default:
            cameraAccessIssue = CameraCaptureAccessIssue(kind: .restricted)
        }
    }

    func openApplicationSettings() {
        guard let settingsURL = URL(string: UIApplication.openSettingsURLString) else { return }
        UIApplication.shared.open(settingsURL)
    }
}

private struct SharedDraftBanner: View {
    let model: ChatModel
    let server: URL
    let user: String?
    @Environment(\.scenePhase) private var phase
    @State private var draft: ShareDraft?
    @State private var reviewing = false
    @State private var importing = false

    var body: some View {
        VStack(spacing: 0) {
            if let draft, let root = ShareDraft.inbox {
                Button("Review shared draft", systemImage: "square.and.arrow.down") {
                    reviewing = true
                }
                .disabled(importing)
                .sheet(isPresented: $reviewing) {
                    NavigationStack {
                        List {
                            Section("Destination") {
                                Text(server.absoluteString)
                                Text(user ?? model.accountID.rawValue)
                                Text(model.conversation.title)
                                Text("To change destination, close this preview and switch account or chat.")
                                    .font(.footnote)
                            }
                            Section("Draft") {
                                if !draft.text.isEmpty { Text(draft.text) }
                                ForEach(draft.images, id: \.self) { name in
                                    let url = draft.directory(in: root).appendingPathComponent(name)
                                    if let image = thumbnail(url) {
                                        Image(uiImage: image).resizable().scaledToFit()
                                    }
                                }
                            }
                            Section {
                                Button(draft.images.isEmpty ? "Add to composer" : "Upload images and add to composer") {
                                    importing = true
                                    reviewing = false
                                    Task { await consume(draft, root: root) }
                                }
                                .disabled(!model.canEditDraft || (!draft.images.isEmpty && !model.canStageAttachments))
                                Button("Discard draft", role: .destructive) {
                                    if draft.claim(in: root) {
                                        try? FileManager.default.removeItem(at: draft.directory(in: root))
                                        draft.release()
                                    }
                                    reviewing = false
                                    reload()
                                }
                            } footer: {
                                Text("Review the message in the composer before tapping Send.")
                            }
                        }
                        .navigationTitle("Shared draft")
                        .toolbar { Button("Close") { reviewing = false } }
                    }
                }
            }
        }
        .onChange(of: phase, initial: true) { _, value in
            if value == .active && !importing { reload() }
        }
    }

    private func thumbnail(_ url: URL) -> UIImage? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 720
        ]
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
        else { return nil }
        return UIImage(cgImage: image)
    }

    private func reload() {
        draft = ShareDraft.inbox.flatMap { ShareDraft.pending(in: $0).first }
    }

    private func consume(_ original: ShareDraft, root: URL) async {
        defer { importing = false; reload() }
        let folder = original.directory(in: root)
        let files = FileManager.default
        guard original.claim(in: root) else { return }
        defer { original.release() }
        let destination = model.conversation
        var remaining = original
        do {
            for name in original.images {
                guard model.canStageAttachments, model.conversation.id == destination.id,
                      let manager = model.uploadManager, let target = destination.target
                else { throw CocoaError(.userCancelled) }
                let url = folder.appendingPathComponent(name)
                _ = try await manager.stage(
                    data: Data(contentsOf: url, options: .mappedIfSafe),
                    filename: name, mimeType: nil, conversationID: destination.id,
                    target: target, isTemporary: destination.isTemporaryConversation
                )
                try remaining.recordStagedImage(in: root)
            }
            if !original.text.isEmpty {
                guard model.conversation.id == destination.id, model.insertPromptIntoDraft(original.text)
                else { throw CocoaError(.userCancelled) }
                await model.checkpointDraft()
                try files.removeItem(at: folder)
            }
        } catch {
            model.errorMessage = "Could not import the full draft. Check the composer before trying again."
        }
    }
}
