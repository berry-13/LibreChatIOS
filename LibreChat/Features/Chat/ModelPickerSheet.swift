import LibreChatDomain
import SwiftUI

struct ModelPickerSheet: View {
    let providers: [TargetProviderGroup]
    let currentOptionID: ChatTargetOption.ID?
    let chatModel: ConversationListModel?
    var title: String? = nil
    let select: @MainActor (ChatTargetOption) -> Void
    @Environment(\.dismiss) private var dismiss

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
                    List(providers) { provider in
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
