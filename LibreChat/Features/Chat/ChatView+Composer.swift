import ImageIO
import LibreChatProtocol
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
                    ? "Both models get each new message, the files and the chat so far while this chat is open."
                    : "Both models get your next message, the files and the chat so far.")
                    .font(.caption)
                    .foregroundStyle(Color.hint)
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

            // A chat that cannot be shown says so on the page, with a way on.
            if let disabledReason = model.generationDisabledReason, model.hasValidMessageTree {
                ComposerNotice(text: disabledReason, systemImage: "info.circle")
                    .accessibilityIdentifier("generation-compatibility-warning")
            }

            if let uploadNotice = model.uploadNotice {
                ComposerNotice(text: uploadNotice, systemImage: "paperclip")
                    .accessibilityIdentifier("attachment-status")
            }

            if let problem {
                ComposerNotice(
                    text: problem,
                    systemImage: "exclamationmark.triangle.fill",
                    isError: true,
                    action: errorAction,
                    // Without its button nothing could be sent any more.
                    dismiss: errorAction == nil ? { model.errorMessage = nil } : nil
                )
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
                items: model.activeFollowUpItems.filter { !isAnswering($0) },
                isBusy: model.isFollowUpMutationInProgress,
                canRetry: { model.canRetryQueuedFollowUp($0) },
                retry: { model.retryQueuedFollowUp($0) },
                remove: { model.removeQueuedFollowUp($0) }
            )

            messageBox
                .task {
                    guard PreviewScreens.state == "sizes", model.conversation.id.rawValue == "preview-1" else { return }
                    try? await Task.sleep(for: .seconds(2))
                    guard !Task.isCancelled else { return }
                    model.draft = "Plan a weekend.\nTwo nights.\nNo car."
                    model.thinkingSetting = ReasoningSettingResolver.resolve(
                        endpoint: "openAI", model: "gpt-5.2", isAgent: false, config: .init(json: nil))
                    model.uploads = [.init(profileID: model.profileID, accountID: model.accountID,
                        conversationID: model.conversation.id, localURL: URL(fileURLWithPath: "/tmp/plan.pdf"),
                        filename: "Plan.pdf", mimeType: "application/pdf", progress: 1, state: .completed,
                        remoteFile: .init(id: "plan", filename: "Plan.pdf", mimeType: "application/pdf"))]
                }
                .onChange(of: isComposerFocused) { _, focused in
                    if PreviewScreens.state == "sizes" && focused { model.isStreaming = true }
                }
        }
        // Queue churn (a message queued, drained, or cancelled) animates as
        // one motion so the composer never jumps; the send-slot symbol swap
        // is animated by the control's own scoped animation.
        .animation(
            reduceMotion ? nil : .snappy(duration: 0.22),
            value: model.activeFollowUpItems.map(\.id)
        )
        .animation(
            reduceMotion ? .easeOut(duration: 0.15) : .snappy(duration: 0.22),
            value: model.composerUploads.map(\.id)
        )
        .animation(
            reduceMotion ? .easeOut(duration: 0.15) : .snappy(duration: 0.22),
            value: model.preparingAttachmentCount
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

    private var errorAction: ComposerNotice.Action? {
        if model.canResume {
            return .init(title: "Resume") { model.retryRecovery() }
        }
        guard offersReload || model.isReloading else { return nil }
        return .init(title: "Try again", isRunning: model.isReloading) { loadAgain() }
    }

    /// When nothing could be loaded the page itself offers to try again.
    private var offersReload: Bool {
        model.needsReload && (model.state == .loaded || !model.messages.isEmpty)
    }

    private var problem: String? {
        if let message = model.errorMessage { return message }
        guard offersReload, model.generationDisabledReason == nil else { return nil }
        return "This chat did not load completely. Load it again before sending."
    }

    // MARK: - Message box

    /// The box rests as one row and opens to two when someone writes. Wide
    /// windows keep it open, since the room is there.
    private var isMessageBoxOpen: Bool {
        horizontalSizeClass == .regular || isComposerFocused || !model.draft.isEmpty
            || hasAttachments || !model.selectedSkillNames.isEmpty
            || model.pendingReasoning != nil || isShowingModelPicker
    }

    private var hasAttachments: Bool {
        !model.composerUploads.isEmpty || model.preparingAttachmentCount > 0
    }

    private var attachmentTransition: AnyTransition {
        reduceMotion ? .opacity : .scale(scale: 0.8).combined(with: .opacity)
    }

    private var hasDraftText: Bool {
        !model.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var messageBox: some View {
        let isOpen = isMessageBoxOpen
        let shape = RoundedRectangle(cornerRadius: 28, style: .continuous)
        return VStack(spacing: 0) {
            if hasAttachments { attachmentRow.transition(.opacity) }
            if !model.selectedSkillNames.isEmpty { skillRow.transition(.opacity) }
            MessageBoxLayout(isOpen: isOpen) {
                draftField
                    .layoutValue(key: MessageBoxSlotKey.self, value: .field)
                if hasDraftCopy {
                    draftCopy
                        .layoutValue(key: MessageBoxSlotKey.self, value: .copy)
                }
                composerPlusButton
                    .layoutValue(key: MessageBoxSlotKey.self, value: .leading)
                if isOpen {
                    messageBoxOptions
                        .layoutValue(key: MessageBoxSlotKey.self, value: .options)
                        .transition(.opacity)
                }
                messageBoxTrailing
                    .layoutValue(key: MessageBoxSlotKey.self, value: .trailing)
            }
        }
        // Rows that scroll sideways end at the round corners of the box.
        .clipShape(shape)
        // Anywhere in the box that is not a button starts writing.
        .contentShape(shape)
        .onTapGesture { if model.canEditDraft { isComposerFocused = true } }
        .adaptiveGlass(in: shape)
        .animation(reduceMotion ? nil : .snappy(duration: 0.25), value: isOpen)
        .animation(reduceMotion ? nil : .snappy(duration: 0.25), value: model.selectedSkillNames)
    }

    /// What goes with the next message, above its text.
    private var attachmentRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(model.composerUploads) { upload in
                    UploadChip(
                        upload: upload,
                        cancel: { model.cancelUpload(upload) },
                        retry: { model.retryUpload(upload) },
                        reconcile: { model.reconcileUpload(upload) }
                    )
                    .transition(attachmentTransition)
                }
                ForEach(model.preparingAttachments, id: \.self) { id in
                    PreparingAttachmentTile { model.cancelPreparingAttachment(id) }
                        .transition(attachmentTransition)
                }
            }
            .padding(.horizontal, 12)
            .padding(.top, 12)
        }
        .accessibilityLabel("Attachments")
    }

    private var skillRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(model.selectedSkillNames, id: \.self) { name in
                    Button {
                        model.removeSelectedSkill(named: name)
                    } label: {
                        Label(name, systemImage: "xmark")
                            .font(.caption.weight(.medium))
                            .padding(.horizontal, 14)
                            .frame(minHeight: 44)
                            .background(Color(uiColor: .secondarySystemFill), in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Remove \(name) Skill")
                }
            }
            .padding(.horizontal, 12)
            .padding(.top, 8)
        }
        .accessibilityLabel("Selected Skills")
        .accessibilityIdentifier("selected-skills")
    }

    private var draftLines: Int { needsCompactComposer ? 2 : 8 }

    /// A longer text fills the box in any case.
    private var hasDraftCopy: Bool { !model.draft.isEmpty && model.draft.utf8.count <= 4_000 }

    /// Only for its height.
    private var draftCopy: some View {
        Text(model.draft.hasSuffix("\n") ? model.draft + " " : model.draft)
            .lineLimit(draftLines)
            .hidden()
            .accessibilityHidden(true)
    }

    private var draftField: some View {
        let closedTargetHint: String = {
            guard !isMessageBoxOpen, model.conversation.target != nil else { return "" }
            return "Writes to \(executionPresentation.target)."
        }()
        return TextField(
            "Message",
            text: $model.draft,
            prompt: Text(messagePrompt).foregroundStyle(Color.hint),
            axis: .vertical
        )
        .lineLimit(1...draftLines)
        .textFieldStyle(.plain)
        .focused($isComposerFocused)
        .onChange(of: model.draft) { model.draftChanged() }
        .disabled(!model.canEditDraft)
        .accessibilityLabel("Message")
        .accessibilityHint(closedTargetHint)
        .accessibilityActions {
            if !isMessageBoxOpen, model.canStartNewChatWithAnotherTarget {
                Button("Choose model or agent") {
                    refocusesAfterModelPicker = isComposerFocused
                    isShowingModelPicker = true
                    Task { await conversationListModel.loadTargets() }
                }
            }
        }
        .accessibilityIdentifier("composer-draft")
    }

    /// Names who will answer while the box rests. Long names would wrap the
    /// one-row box, so they stay in the model button.
    private var messagePrompt: String {
        let name = executionPresentation.target
        guard model.conversation.target != nil, name.count <= 22, !dynamicTypeSize.isAccessibilitySize else {
            return "Message"
        }
        return "Message \(name)"
    }

    private var composerPlusButton: some View {
        let skillsAvailable = canUseSkills() || !model.selectedSkillNames.isEmpty
        return Menu {
            composerMenuActions
        } label: {
            Image(systemName: "plus")
                .font(.system(size: 21, weight: .medium))
                .foregroundStyle(.primary)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .onHold(isEnabled: model.canStageAttachments) { openRecentPhotos() }
        .popover(isPresented: $isShowingRecentPhotos, arrowEdge: .bottom) { recentPhotos }
        .disabled(
            !(hasResponseActions || model.canStageAttachments
                || (skillsAvailable && model.canPresentSkills)
                || (canUsePrompts() && model.canEditDraft))
        )
        .accessibilityLabel("Message actions")
        .accessibilityHint("Add content or manage a running response.")
        .accessibilityActions {
            if model.canStageAttachments { Button("Recent photos") { openRecentPhotos() } }
        }
        .accessibilityIdentifier("attachment-menu")
    }

    private func openRecentPhotos() {
        guard model.canStageAttachments else { return }
        Haptics.impact(.light)
        isShowingRecentPhotos = true
    }

    private var recentPhotos: some View {
        RecentPhotos { photo in
            isShowingRecentPhotos = false
            photoItems = [photo]
        } showAll: {
            picksFromAllPhotos = true
            isShowingRecentPhotos = false
        }
        // The picker can only come once this window is gone.
        .onDisappear {
            if picksFromAllPhotos { isPickingPhoto = true }
            picksFromAllPhotos = false
        }
        .presentationCompactAdaptation(.popover)
    }

    /// What the next message runs with. The thinking level shortens to its
    /// icon first; what still does not fit scrolls sideways.
    private var messageBoxOptions: some View {
        ViewThatFits(in: .horizontal) {
            optionControls(isCompact: false)
            optionControls(isCompact: true)
            ScrollView(.horizontal, showsIndicators: false) {
                optionControls(isCompact: true)
            }
            .mask {
                HStack(spacing: 0) {
                    Rectangle()
                    LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing)
                        .frame(width: 16)
                }
            }
        }
        .frame(height: 44)
    }

    private func optionControls(isCompact: Bool) -> some View {
        HStack(spacing: 0) {
            composerModelButton

            if let setting = model.thinkingSetting {
                ThinkingLevelControl(
                    setting: setting,
                    value: model.displayedReasoning,
                    isDisabled: !model.canEditDraft,
                    isCompact: isCompact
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
        }
        .fixedSize(horizontal: true, vertical: false)
    }

    var executionPresentation: ComposerExecutionSummaryPresentation {
        ComposerExecutionSummaryPresentation(
            targetSpec: PreviewScreens.state == "sizes" ? "North Atlantic Research Assistant 2026" : model.executionTargetSpec,
            model: executionRoutesToNamedAgent ? nil : model.executionTargetModel,
            selectedAgentOrAssistant: executionAgentOrAssistantLabel,
            endpoint: model.executionTargetEndpoint,
            attachmentCount: model.uploads.count,
            attachmentState: model.executionAttachmentState,
            serverHost: serverBaseURL.host,
            executionCapabilities: model.executionCapabilities
        )
    }

    private var composerModelButton: some View {
        Button {
            refocusesAfterModelPicker = isComposerFocused
            isShowingModelPicker = true
            Task { await conversationListModel.loadTargets() }
        } label: {
            HStack(spacing: 4) {
                Text(executionPresentation.target)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: 170)
                Image(systemName: "chevron.down")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(Color.hint)
                    .accessibilityHidden(true)
            }
            .font(.subheadline.weight(.medium))
            .foregroundStyle(.primary)
            .padding(.horizontal, 8)
            .frame(height: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!model.canStartNewChatWithAnotherTarget)
        .accessibilityLabel("Message setup")
        .accessibilityValue(executionPresentation.accessibilityValue)
        .accessibilityHint(
            model.targetSwitchDisabledReason
                ?? "Opens the list of models. This chat stays as it is."
        )
        .accessibilityIdentifier("execution-envelope")
    }

    private var messageBoxTrailing: some View {
        HStack(spacing: 0) {
            contextUsageControl

            if canUseVoiceDictation() {
                composerDictationButton
            }

            // The button that takes the text keeps the same place when the
            // reply ends under the finger, so Stop is the one that moves.
            let isQueueing = model.isStreaming && hasDraftText
            if isQueueing {
                composerStopButton
                    .frame(width: 44, height: 44)
            }

            // Nothing to send yet and dictation is one tap away: the mic
            // stands alone instead of next to a grey circle.
            if composerTrailingState != .send || hasDraftText || !canUseVoiceDictation() {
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
                .transition(reduceMotion ? .opacity : .scale(scale: 0.7).combined(with: .opacity))
            }
        }
        .animation(reduceMotion ? nil : .smooth(duration: 0.18), value: composerTrailingState)
        .animation(reduceMotion ? nil : .smooth(duration: 0.18), value: hasDraftText)
    }

    // MARK: - Composer trailing state

    /// The right-hand filled circle keeps a fixed 44pt slot whenever there is
    /// text or a running reply (always, without dictation): solid gray while a
    /// send isn't possible yet, black/white when ready, stop while generating, and an X
    /// while a message waits in the follow-up queue, so normal, queued, and
    /// generating states swap symbols in place without resizing the control
    /// row.
    private enum ComposerTrailingState: Equatable {
        case stop
        case send
        case cancelQueued
    }

    private var composerTrailingState: ComposerTrailingState {
        // With words typed the arrow stands here and Stop moves aside.
        if model.isStreaming, hasDraftText { return .send }
        if model.isStreaming || model.isStopping { return .stop }
        if nextQueuedFollowUpItem != nil { return .cancelQueued }
        return .send
    }

    /// Its message is in the chat above and the reply is arriving.
    private func isAnswering(_ item: FollowUpQueueItem) -> Bool {
        guard case let .admitted(_, handle) = item.state else { return false }
        return model.isStreaming && handle == model.activeGeneration
    }

    /// The front of the queue: the queued message the X control cancels.
    private var nextQueuedFollowUpItem: FollowUpQueueItem? {
        model.activeFollowUpItems.first { item in
            if case .queued = item.state { return true }
            return false
        }
    }

    /// One button for sending and queueing: a reply that ends under the finger
    /// must not take the button, and with it the tap, away.
    private var composerSendButton: some View {
        let isQueueing = model.isStreaming
        let canSubmit = isQueueing
            ? model.canSubmitDuringReply
            : model.canSend && !model.isSteeringMutationInProgress
        // Enabled is pure black/white (never a tinted or translucent fill);
        // the not-ready state is a solid gray circle that stays clearly
        // visible in both appearances.
        let sendFill = colorScheme == .dark ? Color.white : Color.black
        let sendGlyph = colorScheme == .dark ? Color.black : Color.white
        return Button {
            Haptics.impact(.light)
            // The reply needs the room the keyboard takes on a phone.
            if !model.isStreaming, horizontalSizeClass != .regular { isComposerFocused = false }
            submitDraft()
        } label: {
            Image(systemName: "arrow.up")
                .font(.system(size: 17, weight: .bold))
                .foregroundStyle(canSubmit ? sendGlyph : Color(uiColor: .systemBackground))
                .frame(width: 38, height: 38)
                .background(
                    canSubmit ? sendFill : Color.primary.opacity(0.16),
                    in: Circle()
                )
                .frame(width: 44, height: 44)
                .contentShape(Circle())
        }
        .buttonStyle(SendButtonStyle(reduceMotion: reduceMotion))
        .disabled(!canSubmit)
        .accessibilityLabel(isQueueing ? "Queue message" : "Send message")
        .accessibilityHint(isQueueing
            ? (canSubmit ? nil : model.followUpQueueDisabledReason) ?? "Sends after the current response finishes."
            : model.generationDisabledReason ?? "Send the message and its attachments.")
        .accessibilityIdentifier(isQueueing ? "composer-queue" : "composer-send")
        .transition(reduceMotion ? .opacity : .scale(scale: 0.7, anchor: .center).combined(with: .opacity))
    }

    private var composerStopButton: some View {
        Button {
            Haptics.impact(.light)
            model.stop()
        } label: {
            // One filled circle at a time: Stop steps back while the queue
            // button stands beside it.
            let isPrimary = !hasDraftText
            Image(systemName: model.isStopping ? "hourglass" : "stop.fill")
                .font(.system(size: 17, weight: .bold))
                .foregroundStyle((colorScheme == .dark) == isPrimary ? Color.black : Color.white)
                .frame(width: 38, height: 38)
                .background(
                    isPrimary ? (colorScheme == .dark ? Color.white : Color.black) : Color.secondary.opacity(0.25),
                    in: Circle()
                )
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
            Haptics.impact(.light)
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
                .foregroundStyle(Color.hint)
                .frame(width: 44, height: 44)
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

/// A reason or a problem above the message box, in reading size.
private struct ComposerNotice: View {
    struct Action {
        let title: String
        var isRunning = false
        let run: () -> Void
    }

    let text: String
    let systemImage: String
    var isError = false
    var action: Action?
    var dismiss: (() -> Void)?

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: systemImage)
                .foregroundStyle(isError ? Color.red : Color.hint)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 6) {
                Text(text)
                    .foregroundStyle(isError ? Color.primary : Color.hint)
                    .fixedSize(horizontal: false, vertical: true)
                if let action {
                    // The system's grey button cannot be seen on glass.
                    Button(action.title, action: action.run)
                        .buttonStyle(.main)
                        .disabled(action.isRunning)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if let dismiss {
                Button(action: dismiss) {
                    Image(systemName: "xmark")
                        .foregroundStyle(Color.hint)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Dismiss error")
            }
        }
        .font(.subheadline)
        .padding(.leading, 14)
        .padding(.trailing, dismiss == nil ? 14 : 4)
        .padding(.vertical, 10)
        .adaptiveGlass(in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .accessibilityElement(children: .contain)
        .modifier(EscapeDismissAction(dismiss: dismiss))
    }
}

private struct EscapeDismissAction: ViewModifier {
    let dismiss: (() -> Void)?

    func body(content: Content) -> some View {
        if let dismiss {
            content.accessibilityAction(.escape, dismiss)
        } else {
            content
        }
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
                .padding(.horizontal, 14)
                .frame(minHeight: 44)
                .adaptiveGlass(in: Capsule())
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
