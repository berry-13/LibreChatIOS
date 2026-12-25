import LibreChatDomain
import SwiftUI

/// Second page: the selected provider's models only, with a back affordance
/// supplied by the enclosing NavigationStack push.
struct ProviderModelList: View {
    let provider: TargetProviderGroup
    let currentOptionID: ChatTargetOption.ID?
    let chatModel: ConversationListModel?
    let start: @MainActor (ChatTargetOption) -> Void

    var body: some View {
        List {
            Section {
                ForEach(provider.options) { option in
                    ChatTargetOptionButton(
                        option: option,
                        category: provider.category,
                        isSelected: option.id == currentOptionID,
                        chatModel: chatModel,
                        start: start
                    )
                    .accessibilityIdentifier("target-option-\(option.id)")
                }
            } footer: {
                if chatModel != nil {
                    Text("Choosing a model or agent starts a new chat. This conversation stays unchanged.")
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle(provider.name)
        .navigationBarTitleDisplayMode(.inline)
        .accessibilityIdentifier("provider-model-list")
    }
}

/// One model or agent to start with, among the recent ones and in its provider.
struct ChatTargetOptionButton: View {
    let option: ChatTargetOption
    let category: ChatTargetPickerIndex.Category
    let isSelected: Bool
    let chatModel: ConversationListModel?
    let start: @MainActor (ChatTargetOption) -> Void

    var body: some View {
        Button {
            start(option)
        } label: {
            ChatTargetOptionRow(option: option, category: category, isSelected: isSelected)
        }
        .buttonStyle(.plain)
        .disabled(chatModel?.isCreating == true)
        .contextMenu {
            if let chatModel {
                let pinned = chatModel.isFavorite(option)
                Button(pinned ? "Unpin" : "Pin to top of chats", systemImage: pinned ? "pin.slash" : "pin") {
                    Task { await chatModel.toggleFavorite(option) }
                }
            }
        }
    }
}
