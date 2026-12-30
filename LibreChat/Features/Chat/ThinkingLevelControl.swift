import LibreChatDomain
import LibreChatProtocol
import SwiftUI

/// The composer's thinking-level pill, as on the web: it names the level the
/// next turn runs at, and a pick applies to that turn. Levels open as a menu;
/// a thinking budget is typed in.
struct ThinkingLevelControl: View {
    let setting: ReasoningSetting
    let value: ReasoningOverride?
    let isDisabled: Bool
    /// Drops the written level where the row is short; VoiceOver still says it.
    var isCompact = false
    let onPick: (ReasoningOverride) -> Void

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var isEditingBudget = false
    @State private var budgetText = ""

    var body: some View {
        Group {
            if let options = setting.options {
                Menu {
                    Picker("Thinking", selection: levelBinding) {
                        ForEach(options, id: \.self) { level in
                            Text(setting.label(for: level)).tag(level)
                        }
                    }
                } label: {
                    pill
                }
            } else {
                Button {
                    if case let .budget(budget)? = value?.value, budget >= 0 {
                        budgetText = String(budget)
                    } else {
                        budgetText = ""
                    }
                    isEditingBudget = true
                } label: {
                    pill
                }
                .alert("Thinking Budget", isPresented: $isEditingBudget) {
                    TextField("Tokens", text: $budgetText)
                        .keyboardType(.numberPad)
                    if setting.effectiveRange.min == -1 {
                        Button("Auto") { pick(.budget(-1)) }
                    }
                    Button("Cancel", role: .cancel) {}
                    Button("Set") { commitBudget() }
                } message: {
                    Text(budgetRangeText)
                }
            }
        }
        .disabled(isDisabled)
        .accessibilityLabel("Thinking: \(displayText)")
        .accessibilityIdentifier("composer-thinking-button")
    }

    private var pill: some View {
        HStack(spacing: 4) {
            Image(systemName: "brain")
                .imageScale(.small)
            if !isCompact {
                Text(displayText)
                    .lineLimit(1)
            }
            if !isCompact || dynamicTypeSize <= .large {
                Image(systemName: "chevron.down")
                    .font(.caption2.weight(.semibold))
                    .opacity(0.6)
            }
        }
        .font(.subheadline)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 10)
        .frame(minWidth: 44, minHeight: 44)
        .contentShape(Rectangle())
    }

    private var displayText: String {
        switch value?.value {
        case let .level(level)?: setting.label(for: level)
        case let .budget(budget)? where budget >= 0: "\(budget.formatted()) tokens"
        default: "Auto"
        }
    }

    private var levelBinding: Binding<String> {
        Binding(
            get: {
                if case let .level(level)? = value?.value { return level }
                return ""
            },
            set: { pick(.level($0)) }
        )
    }

    private var budgetRangeText: String {
        let range = setting.effectiveRange
        let floor = range.positiveMin ?? max(range.min, 0)
        return "Between \(floor.formatted()) and \(range.max.formatted()) tokens."
    }

    private func pick(_ value: ReasoningOverride.Value) {
        guard let override = ReasoningOverride(key: setting.key, value: value),
              setting.supports(override) else { return }
        onPick(override)
    }

    private func commitBudget() {
        let range = setting.effectiveRange
        let trimmed = budgetText.trimmingCharacters(in: .whitespacesAndNewlines)
        let typed = Int(trimmed) ?? range.min
        pick(.budget(range.clamp(typed)))
    }
}
