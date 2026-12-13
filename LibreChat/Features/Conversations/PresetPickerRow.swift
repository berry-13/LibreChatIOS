import LibreChatDomain
import SwiftUI

struct PresetPickerRow: View {
    let preset: ChatPreset
    let resolution: ConversationListModel.PresetApplicationResolution
    let isSelected: Bool

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: preset.isDefault ? "star.circle.fill" : "slider.horizontal.3")
                .font(.title3)
                .foregroundStyle(preset.isDefault ? Color.accentColor : Color.secondary)
                .frame(width: 28, height: 28)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 3) {
                Text(preset.title)
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }

            Spacer(minLength: 12)
            if resolution.blockingMessage != nil {
                Image(systemName: "exclamationmark.shield")
                    .foregroundStyle(.orange)
                    .accessibilityHidden(true)
            }
            if isSelected {
                Image(systemName: "checkmark")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(.tint)
                    .accessibilityHidden(true)
            }
        }
        .contentShape(Rectangle())
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(preset.title)
        .accessibilityValue(accessibilityValue)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityHint("Selects this preset for review before creating a new chat.")
    }

    private var subtitle: String {
        let target = preset.modelLabel
            ?? preset.target?.model
            ?? preset.target?.spec
            ?? preset.target?.endpoint
            ?? "Missing target"
        return resolution.blockingMessage == nil ? target : "Review required · \(target)"
    }

    private var accessibilityValue: String {
        var values: [String] = []
        if isSelected { values.append("Selected") }
        if preset.isDefault { values.append("Default preset") }
        if let blockingMessage = resolution.blockingMessage { values.append(blockingMessage) }
        return values.joined(separator: ", ")
    }
}
