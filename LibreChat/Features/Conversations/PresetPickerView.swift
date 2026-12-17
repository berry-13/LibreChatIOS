import LibreChatDomain
import SwiftUI

struct PresetPickerView: View {
    @Bindable var model: ConversationListModel
    let selectedPresetID: PresetID?
    let selected: (ChatPreset) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var query = ""

    var body: some View {
        Group {
            if model.isLoadingPresets || model.isLoadingTargets {
                ProgressView("Loading presets")
            } else if let error = model.presetError ?? model.targetError {
                ContentUnavailableView {
                    Label("Presets unavailable", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(error)
                } actions: {
                    Button("Try again") { Task { await reload() } }
                }
            } else if model.availablePresets.isEmpty {
                ContentUnavailableView("No saved presets", systemImage: "square.stack.3d.up")
            } else if matchingPresets.isEmpty {
                ContentUnavailableView.search(text: normalizedQuery)
            } else {
                List(matchingPresets) { preset in
                    let resolution = model.presetResolution(preset)
                    Button {
                        selected(preset)
                        dismiss()
                    } label: {
                        PresetPickerRow(
                            preset: preset,
                            resolution: resolution,
                            isSelected: preset.id == selectedPresetID
                        )
                    }
                    .buttonStyle(.plain)
                    .disabled(resolution.blockingMessage != nil || model.isCreating)
                    .accessibilityIdentifier("preset-option-\(preset.id.rawValue)")
                }
                .listStyle(.insetGrouped)
            }
        }
        .task { await reload() }
        .navigationTitle("Presets")
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $query, prompt: "Search presets")
        .accessibilityIdentifier("preset-picker")
    }

    private func reload() async {
        async let presets: Void = model.loadPresets(forceRefresh: true)
        async let targets: Void = model.loadTargets()
        _ = await (presets, targets)
    }

    private var normalizedQuery: String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var matchingPresets: [ChatPreset] {
        let terms = normalizedQuery
            .split(whereSeparator: { $0.isWhitespace })
            .map { String($0).folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current) }
        guard !terms.isEmpty else { return model.availablePresets }
        return model.availablePresets.filter { preset in
            let searchable = [
                preset.title,
                preset.modelLabel,
                preset.target?.model,
                preset.target?.endpoint,
                preset.target?.spec
            ]
            .compactMap { $0 }
            .joined(separator: " ")
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
            return terms.allSatisfy(searchable.contains)
        }
    }
}
