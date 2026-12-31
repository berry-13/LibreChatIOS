import LibreChatDomain
import LibreChatProtocol
import SwiftUI

struct PresetCreationView: View {
    let target: ChatTargetOption
    let loadSettings: @MainActor () async throws -> ChatParameters
    let save: @MainActor (String, String?, ChatParameters?) async throws -> PresetCreationOutcome
    let saved: @MainActor (ChatPreset) -> Void
    let refreshAfterUnknown: @MainActor () -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @State private var draft = PresetCreationDraft()
    @State private var includeParameters = true
    @State private var settings: ChatParameters = [:]
    @State private var isLoading = true

    // LibreChat stores thinkingDisplay on the turn only.
    private var parameters: ChatParameters {
        settings.filter { $0.key != "promptPrefix" && $0.key != "thinkingDisplay" }
    }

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
                    Text("Files and tools are excluded from this preset.")
                }

                if isLoading {
                    ProgressView("Checking current parameters…")
                }
                if !parameters.isEmpty || settings["thinkingDisplay"] != nil {
                    Section {
                        if !parameters.isEmpty {
                            Toggle("Include current parameters", isOn: $includeParameters)
                            if includeParameters {
                                ForEach(parameters.keys.sorted(), id: \.self) { key in
                                    if let value = parameters[key] {
                                        LabeledContent(ChatParameterPolicy.titles[key] ?? key, value: display(value))
                                    }
                                }
                            }
                        }
                    } footer: {
                        if settings["thinkingDisplay"] != nil {
                            Text("The server does not store thinking display in presets.")
                        }
                    }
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
                        ProblemLabel(errorMessage)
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
            .disabled(isLoading || isSaving)
            .task {
                guard isLoading else { return }
                do {
                    let loaded = try await loadSettings()
                    guard !Task.isCancelled else { return }
                    settings = loaded
                    if case let .text(prefix) = loaded["promptPrefix"] { draft.promptPrefix = prefix }
                } catch {
                    guard !Task.isCancelled else { return }
                    errorMessage = "Current parameters could not be checked. You can save the model without them."
                }
                isLoading = false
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
                        .disabled(isLoading || isSaving || isOutcomeUnknown || !draft.canSave)
                        .accessibilityIdentifier("preset-create-save")
                }
            }
        }
        .interactiveDismissDisabled(isSaving || isOutcomeUnknown)
        .onChange(of: errorMessage) { _, value in
            let isActive = scenePhase == .active
            if let announcement = announcementState.announcement(for: value, isActive: isActive) {
                AccessibilityAnnouncement.post(announcement, isActive: isActive)
            }
        }
    }

    private func display(_ value: ChatParameterValue) -> String {
        switch value {
        case .flag(let enabled): enabled ? "On" : "Off"
        case .number(let number): number.formatted()
        case .text(let text): text.isEmpty ? "Auto" : text
        case .stops(let stops): stops.joined(separator: ", ")
        }
    }

    private func submit() {
        guard !isSaving, !isOutcomeUnknown, draft.canSave else { return }
        isSaving = true
        errorMessage = nil
        Task {
            do {
                let outcome = try await save(
                    draft.normalizedTitle, draft.normalizedPromptPrefix,
                    includeParameters && !parameters.isEmpty ? parameters : nil
                )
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
