import DesignKit
import LibreChatDomain
import LibreChatProtocol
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

    @ViewBuilder
    var comparisonButton: some View {
        if comparisonAllowed {
            Button("Compare next answer", systemImage: "rectangle.split.2x1") {
                isChoosingComparison = true
            }
            .disabled(!model.canStartTurn || isOffline())
        }
    }

    @ViewBuilder
    var comparisonPicker: some View {
        let options = conversationListModel.availableTargets.filter { option in
            if case .resumableV2 = GenerationEndpointPolicy.route(for: option.target) { return true }
            return false
        }
        if options.isEmpty {
            NavigationStack {
                if conversationListModel.isLoadingTargets {
                    ProgressView("Loading models to compare")
                } else {
                    ContentUnavailableView {
                        Label("Nothing to compare with", systemImage: "rectangle.split.2x1")
                    } actions: {
                        Button("Try again") { Task { await conversationListModel.loadTargets(forceRefresh: true) } }
                        Button("Cancel") { isChoosingComparison = false }
                    }
                }
            }
            .task { await conversationListModel.loadTargets() }
        } else {
            ModelPickerSheet(
                providers: TargetProviderGroup.build(from: options),
                currentOptionID: model.comparison?.id,
                chatModel: nil,
                title: "Compare next answer with"
            ) { option in
                isChoosingComparison = false
                guard model.canStartTurn else { return }
                model.comparison = option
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

    /// Instructions belong to the preset, not the catalog identity. A
    /// conversation with its own prefix can still match a unique model.
    private var presetOption: ChatTargetOption? {
        if let currentCanvasOption { return currentCanvasOption }
        guard let target = model.conversation.target else { return nil }
        let matches = conversationListModel.availableTargets.filter {
            target.hasSameParameterTarget(as: $0.target)
        }
        return matches.count == 1 ? matches.first : nil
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
                            if let option = presetOption {
                                presetSheet = .create(option, model.conversation)
                            }
                        }
                        .disabled(!conversationListModel.canCreatePresets || presetOption == nil)
                        .accessibilityIdentifier("preset-save-current")
                    }
                }
            }
            .presentationDetents([.medium, .large])
        case .create(let target, let conversation):
            PresetCreationView(
                target: target,
                loadSettings: {
                    guard conversation.hasPresetSettings(for: target.target) else { return [:] }
                    let policy = try await repository.parameterPolicy(for: target.target)
                    return policy.presetSettings(from: conversation)
                },
                save: { title, promptPrefix, parameters in
                    try await conversationListModel.createPreset(
                        title: title,
                        promptPrefix: promptPrefix,
                        reviewedTarget: target,
                        parameters: parameters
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

extension ChatView {
    @ViewBuilder
    var parametersButton: some View {
        if model.thinkingTarget != nil && (parameterTarget == model.thinkingTarget || model.conversation.hasPendingParameters) {
            Button("Parameters", systemImage: "slider.horizontal.3") { isShowingParameters = true }
                .disabled(isOffline() || model.isStreaming || model.activeGeneration != nil)
        }
    }

    @ViewBuilder
    var parameterEditor: some View {
        if let target = model.thinkingTarget {
            let conversation = model.conversation
            ChatParameterSheet(
                repository: repository, target: target, conversation: conversation,
                onUnauthorized: onUnauthorized
            ) { values in
                guard model.conversation.id == conversation.id, model.thinkingTarget == target,
                      !model.isStreaming, model.activeGeneration == nil else { return }
                if let values {
                    model.conversation.parameterEdits = values
                } else {
                    model.conversation.discardParameterEdits()
                }
            }
            .id(conversation.id)
        }
    }
}

struct ChatParameterSheet: View {
    let repository: LibreChatRepository
    let target: ConversationTarget
    let conversation: LibreChatDomain.Conversation
    let onUnauthorized: @MainActor () async -> Void
    let apply: (ChatParameters?) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var policy: ChatParameterPolicy?
    @State private var values: ChatParameters = [:]
    @State private var numbers: [String: String] = [:]
    @State private var failure: String?
    @State private var attempt = 0

    var body: some View {
        NavigationStack {
            Group {
                if let policy, !policy.fields.isEmpty {
                    form(policy)
                } else if policy != nil {
                    ContentUnavailableView {
                        Label("No adjustable parameters", systemImage: "slider.horizontal.3")
                    } description: {
                        Text("This provider has no settings you can change.")
                    } actions: {
                        discardButton
                    }
                } else if let failure {
                    ContentUnavailableView {
                        Label("Parameters unavailable", systemImage: "exclamationmark.triangle")
                    } description: {
                        Text(failure)
                    } actions: {
                        Button("Try again") { attempt += 1 }
                        discardButton
                    }
                } else {
                    ProgressView("Loading parameters…")
                }
            }
            .navigationTitle("Parameters")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                if let policy, !policy.fields.isEmpty {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Apply") {
                            apply(policy.filtered(values))
                            dismiss()
                        }
                        .disabled(policy.fields.contains { !valid($0) })
                    }
                }
            }
            .task(id: attempt) {
                #if DEBUG
                if let audit = ParityAudit.current {
                    if audit.failed { failure = audit.failure }
                    else if !audit.loading {
                        policy = ChatParameterPolicy(target: target, startup: audit.startup, endpoint: nil)
                        if !audit.empty {
                            values = ["temperature": .number(0.5), "max_tokens": .number(4096)]
                            numbers = ["temperature": "0.5", "max_tokens": "4096"]
                        }
                    }
                    return
                }
                #endif
                failure = nil
                do {
                    let loaded = try await repository.parameterPolicy(for: target)
                    guard !Task.isCancelled else { return }
                    var initial = conversation.savedParameters ?? [:]
                    if let prefix = target.promptPrefix { initial["promptPrefix"] = .text(prefix) }
                    values = loaded.filtered(conversation.parameterEdits ?? initial)
                    for (key, value) in values {
                        if case let .number(n) = value {
                            numbers[key] = n.formatted(.number.grouping(.never).precision(.fractionLength(0...12)))
                        }
                    }
                    policy = loaded
                } catch {
                    guard !Task.isCancelled else { return }
                    if error.isUnauthorized { await onUnauthorized() }
                    failure = error.userFacingMessage
                }
            }
        }
    }

    @ViewBuilder
    private var discardButton: some View {
        if conversation.hasPendingParameters {
            Button("Discard parameter changes", role: .destructive) {
                apply(nil)
                dismiss()
            }
        }
    }

    private func form(_ policy: ChatParameterPolicy) -> some View {
        Form {
            Section {
                LabeledContent("Model", value: target.model ?? target.endpoint)
                Button("Reset to defaults") {
                    values.removeAll()
                    numbers.removeAll()
                    stopFields = nil
                }
                .disabled(values.isEmpty && numbers.isEmpty)
            } footer: {
                Text("Changes apply to this chat starting with your next message. Leave fields blank to use provider defaults. A thinking level chosen in the composer takes priority for that turn.")
            }
            ForEach(policy.fields) { field in
                Section {
                    control(field)
                } header: {
                    switch field.control {
                    case .number, .text, .stops: Text(field.title)
                    default: EmptyView()
                    }
                } footer: {
                    if !valid(field) {
                        Text("Check this value before applying.").foregroundStyle(.red)
                    }
                }
            }
        }
        .scrollDismissesKeyboard(.interactively)
    }

    private func valid(_ field: ChatParameter) -> Bool {
        if let value = values[field.id] { return field.accepts(value) }
        return numbers[field.id, default: ""].isEmpty
    }

    @ViewBuilder
    private func control(_ field: ChatParameter) -> some View {
        let key = field.id
        switch field.control {
        case .toggle:
            Picker(field.title, selection: $values[key]) {
                Text("Default").tag(nil as ChatParameterValue?)
                Text("On").tag(Optional(ChatParameterValue.flag(true)))
                Text("Off").tag(Optional(ChatParameterValue.flag(false)))
            }
        case .choice(let options):
            Picker(field.title, selection: $values[key]) {
                Text("Default").tag(nil as ChatParameterValue?)
                ForEach(options, id: \.self) { option in
                    Text(option.isEmpty ? "Auto" : option.replacingOccurrences(of: "_", with: " ").capitalized)
                        .tag(Optional(ChatParameterValue.text(option)))
                }
            }
        case let .number(low, high, integer, floor):
            TextField("Default", text: Binding(
                get: { numbers[key] ?? "" },
                set: { text in
                    numbers[key] = text
                    let separator = Locale.current.decimalSeparator ?? "."
                    let normalized = text.replacingOccurrences(of: separator, with: ".")
                    values[key] = Double(normalized).map(ChatParameterValue.number)
                }
            ))
            .keyboardType(low < 0 ? .numbersAndPunctuation : (integer ? .numberPad : .decimalPad))
            .accessibilityLabel(field.title)
            if let floor, floor > 0 {
                Text("Auto (−1) or \(floor) to \(high.formatted())").font(.footnote).foregroundStyle(.secondary)
            } else {
                Text("\(low.formatted()) to \(high.formatted())").font(.footnote).foregroundStyle(.secondary)
            }
        case .text:
            TextField(field.title, text: Binding(
                get: {
                    if case let .text(value) = values[key] { return value }
                    return ""
                },
                set: { values[key] = $0.isEmpty ? nil : .text($0) }
            ), axis: .vertical)
            .lineLimit(key == "modelLabel" ? 1...1 : 3...12)
        case .stops:
            ForEach(0..<4, id: \.self) { index in
                TextField("Sequence \(index + 1)", text: Binding(
                    get: { stops[index] },
                    set: { text in
                        var updated = stops
                        updated[index] = text
                        stopFields = updated
                        let selected = updated.filter { !$0.isEmpty }
                        values[key] = selected.isEmpty ? nil : .stops(selected)
                    }
                ), axis: .vertical)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            }
        }
    }

    @State private var stopFields: [String]?

    private var stops: [String] {
        if let stopFields { return stopFields }
        if case let .stops(list) = values["stop"] {
            return list + Array(repeating: "", count: 4 - list.count)
        }
        return Array(repeating: "", count: 4)
    }
}
