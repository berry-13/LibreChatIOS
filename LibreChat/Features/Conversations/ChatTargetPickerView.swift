import LibreChatDomain
import SwiftUI

struct ChatTargetPickerView: View {
    private let index: ChatTargetPickerIndex
    @Binding var selectedTargetID: ChatTargetOption.ID?
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""

    private var visibleGroups: [ChatTargetPickerIndex.Group] { index.matching(query) }

    init(
        options: [ChatTargetOption],
        selectedTargetID: Binding<ChatTargetOption.ID?>
    ) {
        index = ChatTargetPickerIndex(options: options)
        _selectedTargetID = selectedTargetID
    }

    var body: some View {
        Group {
            if visibleGroups.isEmpty {
                ContentUnavailableView.search(text: normalizedQuery)
            } else {
                List {
                    ForEach(visibleGroups) { group in
                        Section {
                            ForEach(group.options) { option in
                                Button {
                                    selectedTargetID = option.id
                                    dismiss()
                                } label: {
                                    ChatTargetOptionRow(
                                        option: option,
                                        category: group.category,
                                        isSelected: option.id == selectedTargetID
                                    )
                                }
                                .buttonStyle(.plain)
                                .accessibilityIdentifier("target-option-\(option.id)")
                            }
                        } header: {
                            Label(group.category.title, systemImage: group.category.systemImage)
                        }
                    }
                }
                .listStyle(.insetGrouped)
            }
        }
        .navigationTitle("Choose model or agent")
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $query, prompt: "Search models and agents")
        .accessibilityIdentifier("chat-target-picker")
    }

    private var normalizedQuery: String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
