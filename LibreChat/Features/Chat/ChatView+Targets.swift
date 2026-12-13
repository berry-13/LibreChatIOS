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

    /// Anchored dropdown layer: a scrim plus the provider/preset cards that
    /// hang directly under the top bar like real dropdown menus.
    @ViewBuilder
    var dropdownLayer: some View {
        ZStack(alignment: .top) {
            if isShowingTargetDropdown || isShowingPresetDropdown {
                // Invisible tap-outside catcher: no background dim, matching
                // ChatGPT, which leaves the page untouched behind its menus.
                Rectangle()
                    .fill(Color.clear)
                    .contentShape(Rectangle())
                    .ignoresSafeArea()
                    .onTapGesture { dismissDropdowns() }
                    .accessibilityLabel("Close menu")
                    .accessibilityAddTraits(.isButton)
            }

            if isShowingTargetDropdown {
                TargetDropdownCard(
                    providers: targetDropdownProviders,
                    selectedProvider: $targetDropdownProvider,
                    currentOptionID: currentCanvasOption?.id,
                    isLoading: conversationListModel.isLoadingTargets,
                    errorMessage: conversationListModel.targetError,
                    maximumHeight: dropdownMaximumHeight,
                    retry: { Task { await conversationListModel.loadTargets(forceRefresh: true) } },
                    start: { option in
                        dismissDropdowns()
                        isShowingAttachmentMenu = false
                        startChat(with: option)
                    }
                )
                .transition(reduceMotion ? .opacity : dropdownCardTransition)
                .offset(y: 6)
            }

            if isShowingPresetDropdown {
                PresetDropdownCard(
                    presets: conversationListModel.availablePresets,
                    isLoading: conversationListModel.isLoadingPresets,
                    canSave: conversationListModel.canCreatePresets && currentCanvasOption != nil,
                    maximumHeight: dropdownMaximumHeight,
                    apply: { preset in
                        dismissDropdowns()
                        Task {
                            guard let conversation = await conversationListModel.createConversation(
                                title: preset.title,
                                preset: preset
                            ) else { return }
                            // The include-and-replace path keeps list
                            // reconciliation consistent with the pencil flow.
                            onConversationForked(conversation)
                        }
                    },
                    saveCurrent: {
                        dismissDropdowns()
                        if let option = currentCanvasOption {
                            presetCreationSelection = ChatPresetCreationSelection(target: option)
                        }
                    }
                )
                .transition(reduceMotion ? .opacity : dropdownCardTransition)
                .offset(y: 6)
            }
        }
    }

    func refreshTargetDropdownSnapshot() {
        guard isShowingTargetDropdown, targetDropdownProvider == nil else { return }
        targetDropdownProviders = TargetProviderGroup.build(
            from: conversationListModel.availableTargets
        )
    }

    /// Screen-aware ceiling for the anchored dropdown cards. The message
    /// viewport already excludes the composer and the keyboard, so the cards
    /// shrink (and their lists scroll) on reduced viewports instead of
    /// overflowing past the composer.
    private var dropdownMaximumHeight: CGFloat {
        if chatViewportHeight > 0 {
            return max(180, chatViewportHeight - 16)
        }
        // Before the first viewport measurement (loading states), fall back
        // to a conservative fraction of the screen.
        return min(320, UIScreen.main.bounds.height * 0.34)
    }

    private var dropdownCardTransition: AnyTransition {
        .opacity.combined(with: .scale(scale: 0.96, anchor: .top))
    }

    func dismissDropdowns() {
        withAnimation(.easeIn(duration: 0.14)) {
            isShowingTargetDropdown = false
            isShowingPresetDropdown = false
            targetDropdownProvider = nil
        }
    }
}
