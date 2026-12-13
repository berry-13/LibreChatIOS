import LibreChatDomain
import SwiftUI

/// Second page: the selected provider's models only, with a back affordance
/// supplied by the enclosing NavigationStack push.
private struct ProviderModelList: View {
    let provider: TargetProviderGroup
    let currentOptionID: ChatTargetOption.ID?
    let isCreating: Bool
    let start: @MainActor (ChatTargetOption) -> Void

    var body: some View {
        List {
            Section {
                ForEach(provider.options) { option in
                    Button {
                        start(option)
                    } label: {
                        ChatTargetOptionRow(
                            option: option,
                            category: provider.category,
                            isSelected: option.id == currentOptionID
                        )
                    }
                    .buttonStyle(.plain)
                    .disabled(isCreating)
                    .accessibilityIdentifier("target-option-\(option.id)")
                }
            } footer: {
                Text("Choosing a model or agent starts a new chat. This conversation stays unchanged.")
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle(provider.name)
        .navigationBarTitleDisplayMode(.inline)
        .accessibilityIdentifier("provider-model-list")
    }
}
