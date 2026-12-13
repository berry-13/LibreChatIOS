import DesignKit
import LibreChatDomain
import SwiftUI

struct SkillPickerRow: View {
    let skill: ChatSkillSummary
    let isSelected: Bool
    let isAtLimit: Bool
    let toggle: () -> Void

    var body: some View {
        Button(action: toggle) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(isSelected ? Color.accentColor : .secondary)
                    .imageScale(.large)
                    .frame(width: 28)
                    .frame(minHeight: 44, alignment: .top)
                VStack(alignment: .leading, spacing: 4) {
                    Text(skill.displayTitle)
                        .font(.body.weight(.semibold))
                        .foregroundStyle(.primary)
                    Text(skill.description)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .lineLimit(3)
                    metadata
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!SkillPickerInteractionPolicy.canToggle(
            isSelected: isSelected,
            isSelectable: skill.availability.isSelectable,
            isAtLimit: isAtLimit
        ))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityHint(accessibilityHint)
        .accessibilityIdentifier("skill-option-\(skill.name)")
    }

    private var metadata: some View {
        HStack(spacing: 6) {
            Text(skill.name).monospaced()
            if skill.alwaysApply { Text("Always applied") }
            if let reason = skill.availability.explanation { Text(reason) }
        }
        .font(.caption)
        .foregroundStyle(skill.availability.isSelectable ? Color.secondary : .orange)
    }

    private var accessibilityHint: String {
        if isSelected {
            if let explanation = skill.availability.explanation {
                return "Removes this Skill from the message. \(explanation)."
            }
            return "Removes this Skill from the message"
        }
        return skill.availability.explanation ?? "Adds this Skill to the message"
    }
}
