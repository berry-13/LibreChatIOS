import LibreChatDomain
import SwiftUI

private struct PresetPickerView: View {
    @Bindable var model: ConversationListModel
    let selectedPresetID: PresetID?
    let selected: (ChatPreset) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var query = ""

    var body: some View {
        Group {
            if matchingPresets.isEmpty {
                ContentUnavailableView.search(text: normalizedQuery)
            } else {
                List(matchingPresets) { preset in
                    Button {
                        selected(preset)
                        dismiss()
                    } label: {
                        PresetPickerRow(
                            preset: preset,
                            resolution: model.presetResolution(preset),
                            isSelected: preset.id == selectedPresetID
                        )
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("preset-option-\(preset.id.rawValue)")
                }
                .listStyle(.insetGrouped)
            }
        }
        .navigationTitle("Choose preset")
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $query, prompt: "Search presets")
        .accessibilityIdentifier("preset-picker")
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
