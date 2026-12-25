import LibreChatDomain
import SwiftUI

struct ChatTargetOptionRow: View {
    let option: ChatTargetOption
    let category: ChatTargetPickerIndex.Category
    let isSelected: Bool
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        HStack(spacing: 12) {
            // LibreChat-web's model rows draw an icon only for agents and
            // configured specs (the entity's own avatar or image); plain
            // endpoint models stay text-only.
            if showsIcon {
                EndpointBrandIcon(
                    endpoint: option.target.endpoint,
                    model: option.target.model,
                    iconURL: option.iconURL,
                    iconEndpoint: option.iconEndpoint
                )
                .frame(width: 26, height: 26)
                .accessibilityHidden(true)
            }

            VStack(alignment: .leading, spacing: 3) {
                Text(option.label)
                    .foregroundStyle(.primary)
                    // Versions of a model differ only at the end.
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                if let subtitle = option.subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }

            Spacer(minLength: 12)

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
        .accessibilityLabel(option.label)
        .accessibilityValue(isSelected ? "Selected" : "")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityHint("Starts a new chat with this target.")
    }

    private var categoryGlyph: some View {
        Image(systemName: category.systemImage)
            .frame(width: 28, height: 28)
            .foregroundStyle(.secondary)
            .accessibilityHidden(true)
    }

    /// Web parity (`EndpointModelItem`): only rows that resolve to an
    /// entity image or an endpoint glyph for agents/specs show an icon.
    private var showsIcon: Bool {
        option.target.agentID != nil
            || option.target.endpoint == "agents"
            || option.id.hasPrefix("spec:")
            || option.target.spec != nil
    }
}
