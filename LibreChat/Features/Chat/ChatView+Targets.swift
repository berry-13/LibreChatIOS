import DesignKit
import LibreChatDomain
import SwiftUI
import UIKit

extension ChatView {
    // MARK: - New chat and temporary mode

    func startNewChatFromChat() async {
        guard !isOffline() else { return }
        await conversationListModel.loadTargets()
        // The resolved recent-target default, not blindly the first catalog
        // entry: a New Chat keeps the model or agent the user actually last
        // chose instead of resetting the selection.
        guard let option = conversationListModel.targetCatalog?.effectiveDefaultOption
            ?? conversationListModel.targetCatalog?.options.first,
            let draft = await conversationListModel.createConversation(
                  title: "New Chat",
                  target: option,
                  projectID: model.conversation.projectID
        ) else { return }
        onConversationForked(draft)
    }

    func toggleTemporaryChat() async {
        guard !isOffline() else { return }
        await conversationListModel.loadTargets()
        let option = currentCanvasOption ?? conversationListModel.targetCatalog?.options.first
        guard let option,
              let draft = await conversationListModel.createConversation(
                  title: "New Chat",
                  target: option,
                  projectID: model.conversation.projectID,
                  isTemporary: !model.conversation.isTemporaryConversation
              ) else { return }
        if model.messages.isEmpty {
            model.replaceUnsentDraft(with: draft)
        } else {
            onConversationForked(draft)
        }
    }

    func temporaryChatExplanation(_ policy: TemporaryChatPolicy) -> String {
        let retention = policy.retentionHours.map { " Messages expire after \($0) hours." } ?? ""
        return "Starts a fresh chat that is never saved to history.\(retention)"
    }

    // MARK: - Target dropdown

    /// The option matching the canvas' current routing, for checkmarks,
    /// brand marks, and preset saving. Identity fields (agent/assistant/spec)
    /// match first: LibreChat stores an agent conversation's underlying model
    /// and steering extras on the conversation target, so a full target
    /// fingerprint never equals the catalog's bare option.
    var currentCanvasOption: ChatTargetOption? {
        guard let target = model.conversation.target else { return nil }
        let options = conversationListModel.availableTargets
        if let agentID = target.agentID?.trimmingCharacters(in: .whitespacesAndNewlines),
           !agentID.isEmpty,
           let match = options.first(where: { $0.target.agentID == agentID }) {
            return match
        }
        if let assistantID = target.assistantID?.trimmingCharacters(in: .whitespacesAndNewlines),
           !assistantID.isEmpty,
           let match = options.first(where: { $0.target.assistantID == assistantID }) {
            return match
        }
        if let spec = target.spec?.trimmingCharacters(in: .whitespacesAndNewlines),
           !spec.isEmpty,
           let match = options.first(where: { $0.target.spec == spec }) {
            return match
        }
        guard let fingerprint = try? FollowUpTargetFingerprint(target: target) else { return nil }
        return options.first { (try? FollowUpTargetFingerprint(target: $0.target)) == fingerprint }
    }

    /// The pill names the selected agent or assistant by its real name ,
    /// resolved from the same catalog that supplies its brand mark, and
    /// falls back to the model's generic label only while the catalog has no
    /// matching entry (offline, or the entity was deleted server-side).
    var executionRoutesToNamedAgent: Bool {
        model.executionSelectedAgentOrAssistant != nil
    }

    var executionAgentOrAssistantLabel: String? {
        guard executionRoutesToNamedAgent else { return nil }
        if let option = currentCanvasOption,
           option.target.agentID != nil || option.target.assistantID != nil {
            return option.label
        }
        return model.executionSelectedAgentOrAssistant
    }

    /// Large brand mark for the blank canvas.
    @ViewBuilder
    func canvasBrandIcon(for option: ChatTargetOption) -> some View {
        EndpointBrandIcon(
            endpoint: option.target.endpoint,
            model: option.target.model,
            iconURL: option.iconURL,
            iconEndpoint: option.iconEndpoint,
            size: 96
        )
        .accessibilityHidden(true)
    }

    /// Starts a new chat with the chosen target, leaving this conversation
    /// unchanged.
    private func startChat(with option: ChatTargetOption) {
        Task {
            guard let draft = await conversationListModel.createConversation(
                title: "New Chat",
                target: option,
                projectID: model.conversation.projectID,
                isTemporary: model.conversation.isTemporaryConversation
            ) else { return }
            if model.messages.isEmpty {
                model.replaceUnsentDraft(with: draft)
            } else {
                onConversationForked(draft)
            }
        }
    }

    var modelPicker: some View {
        ModelPickerSheet(
            providers: TargetProviderGroup.build(from: conversationListModel.availableTargets),
            currentOptionID: currentCanvasOption?.id,
            chatModel: conversationListModel
        ) { option in
            isShowingModelPicker = false
            startChat(with: option)
        }
    }

    @ViewBuilder
    func presetPresentation(_ sheet: ChatPresetSheet) -> some View {
        switch sheet {
        case .picker:
            NavigationStack {
                PresetPickerView(model: conversationListModel, selectedPresetID: nil) { preset in
                    Task {
                        guard let conversation = await conversationListModel.createConversation(
                            title: preset.title,
                            preset: preset
                        ) else { return }
                        onConversationForked(conversation)
                    }
                }
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") { presetSheet = nil }
                    }
                    ToolbarItem(placement: .primaryAction) {
                        Button("Save current") {
                            if let option = currentCanvasOption {
                                presetSheet = .create(option)
                            }
                        }
                        .disabled(!conversationListModel.canCreatePresets || currentCanvasOption == nil)
                        .accessibilityIdentifier("preset-save-current")
                    }
                }
            }
            .presentationDetents([.medium, .large])
        case .create(let target):
            PresetCreationView(
                target: target,
                save: { title, promptPrefix in
                    try await conversationListModel.createPreset(
                        title: title,
                        promptPrefix: promptPrefix,
                        reviewedTarget: target
                    )
                },
                saved: { _ in
                    Task { await conversationListModel.loadPresets(forceRefresh: true) }
                },
                refreshAfterUnknown: {
                    Task { await conversationListModel.loadPresets(forceRefresh: true) }
                }
            )
        }
    }
}
