import DesignKit
import LibreChatDomain
import SwiftUI

struct SkillPickerSheet: View {
    @Environment(\.dismiss) private var dismiss
    let model: ChatModel
    @State private var query = ""
    @State private var selection: [String]

    init(model: ChatModel, initialSelection: [String]) {
        self.model = model
        _selection = State(initialValue: initialSelection)
    }

    private var filteredSkills: [ChatSkillSummary] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !needle.isEmpty else { return model.availableSkills }
        return model.availableSkills.filter { skill in
            skill.displayTitle.lowercased().contains(needle)
                || skill.name.lowercased().contains(needle)
                || skill.description.lowercased().contains(needle)
                || skill.category?.lowercased().contains(needle) == true
        }
    }

    private var selectionIsValid: Bool {
        guard !model.isLoadingSkills else { return false }
        guard let catalog = model.skillCatalog, catalog.isComplete else {
            return selection.isEmpty
        }
        return (try? catalog.validatedSelection(selection)) != nil
    }

    var body: some View {
        NavigationStack {
            Group {
                if model.isLoadingSkills && model.availableSkills.isEmpty {
                    ProgressView("Checking Skills access…")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if let error = model.skillCatalogError,
                          model.availableSkills.isEmpty {
                    ContentUnavailableView {
                        Label("Skills unavailable", systemImage: "wand.and.stars")
                    } description: {
                        Text(error)
                    } actions: {
                        Button("Try Again") {
                            Task { await model.refreshSkillCatalog() }
                        }
                    }
                } else if filteredSkills.isEmpty {
                    ContentUnavailableView.search(text: query)
                } else {
                    List {
                        if let error = model.skillCatalogError {
                            Section {
                                Label(error, systemImage: "exclamationmark.triangle")
                                    .font(.callout)
                                    .foregroundStyle(.secondary)
                                    .accessibilityIdentifier("skill-catalog-warning")
                            }
                        }

                        Section {
                            ForEach(filteredSkills) { skill in
                                let isSelected = selection.contains(skill.name)
                                SkillPickerRow(
                                    skill: skill,
                                    isSelected: isSelected,
                                    isAtLimit: selection.count >= 10
                                ) {
                                    if let index = selection.firstIndex(of: skill.name) {
                                        selection.remove(at: index)
                                    } else if selection.count < 10 {
                                        selection.append(skill.name)
                                    }
                                }
                            }
                        }
                    }
                    .listStyle(.insetGrouped)
                }
            }
            .navigationTitle("Skills")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $query, prompt: "Search Skills")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        if model.replaceSelectedSkills(selection) { dismiss() }
                    }
                    .disabled(!selectionIsValid)
                }
            }
            .safeAreaInset(edge: .bottom) {
                Text("\(selection.count) of 10 selected")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                    .background(.bar)
                    .accessibilityIdentifier("skill-selection-count")
            }
            .task { await model.refreshSkillCatalog() }
        }
        .accessibilityIdentifier("skill-picker-sheet")
    }
}
