import LibreChatDomain
import SwiftUI

struct ModelPickerSheet: View {
    let providers: [TargetProviderGroup]
    let currentOptionID: ChatTargetOption.ID?
    let chatModel: ConversationListModel?
    var title: String? = nil
    let select: @MainActor (ChatTargetOption) -> Void
    @Environment(\.dismiss) private var dismiss

    /// The last models and agents used, as far as they are still offered.
    private var recent: [ChatTargetOption] {
        let options = providers.flatMap(\.options)
        let recent = (chatModel?.recentOptionIDs ?? []).compactMap { id in options.first { $0.id == id } }
        // The current model alone is no choice.
        return recent.count == 1 && recent[0].id == currentOptionID ? [] : Array(recent.prefix(3))
    }

    private func category(of option: ChatTargetOption) -> ChatTargetPickerIndex.Category {
        providers.first { $0.options.contains(option) }?.category ?? .models
    }

    var body: some View {
        NavigationStack {
            Group {
                if providers.isEmpty, let chatModel {
                    if chatModel.isLoadingTargets {
                        ProgressView("Loading models and agents")
                    } else {
                        ContentUnavailableView {
                            Label("Models unavailable", systemImage: "exclamationmark.triangle")
                        } description: {
                            Text(chatModel.targetError ?? "No models are available.")
                        } actions: {
                            Button("Try again") {
                                Task { await chatModel.loadTargets(forceRefresh: true) }
                            }
                        }
                    }
                } else {
                    List {
                        if !recent.isEmpty {
                            Section("Recent") {
                                ForEach(recent) { option in
                                    ChatTargetOptionButton(
                                        option: option,
                                        category: category(of: option),
                                        isSelected: option.id == currentOptionID,
                                        chatModel: chatModel,
                                        start: select
                                    )
                                    .accessibilityIdentifier("recent-option-\(option.id)")
                                }
                            }
                        }
                        Section {
                            ForEach(providers) { provider in
                                NavigationLink {
                                    ProviderModelList(
                                        provider: provider,
                                        currentOptionID: currentOptionID,
                                        chatModel: chatModel,
                                        start: select
                                    )
                                } label: {
                                    ProviderRow(provider: provider)
                                }
                                .accessibilityIdentifier("target-provider-\(provider.id)")
                            }
                        } header: {
                            if !recent.isEmpty { Text("All") }
                        }
                    }
                    .accessibilityIdentifier("target-dropdown")
                }
            }
            .navigationTitle(title ?? (chatModel == nil ? "Choose model" : "Models and agents"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}
