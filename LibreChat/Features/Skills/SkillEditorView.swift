import LibreChatDomain
import LibreChatProtocol
import SwiftUI

/// Creates a skill, or opens one to edit or delete, with the web form's
/// fields and rules. Saving sends only what changed, against the version
/// that was opened, so an edit made elsewhere is refused rather than lost.
struct SkillEditorView: View {
    let repository: LibreChatRepository
    /// Nil creates a new skill.
    let skillID: SkillID?
    let onUnauthorized: @MainActor () async -> Void
    let onChange: @MainActor () async -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var skill: LibreChatSkillDTO?
    @State private var draft = SkillDraft()
    @State private var isLoading = false
    @State private var isSaving = false
    @State private var errorMessage: String?
    @State private var isConfirmingDelete = false
    @State private var isConfirmingDiscard = false
    @State private var files: [LibreChatSkillFileDTO] = []
    @State private var isAddingFile = false
    @State private var canShare = false
    @State private var isSharing = false

    var body: some View {
        Form {
            if let errorMessage {
                Section {
                    Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.red)
                }
            }
            if skill?.isExternallyManaged == true {
                Section {
                    Label("This skill is synced from elsewhere and is read-only here.", systemImage: "lock")
                        .foregroundStyle(.secondary)
                }
            }
            Section {
                TextField("brand-guidelines", text: $draft.name)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .accessibilityLabel("Name")
            } header: {
                Text("Name")
            }
            .disabled(fieldsLocked)
            Section {
                TextField(
                    "Apply Acme Corp brand guidelines to presentations and documents...",
                    text: $draft.description,
                    axis: .vertical
                )
                .lineLimit(2...6)
                .accessibilityLabel("Description")
            } header: {
                Text("Description")
            } footer: {
                Text("Be specific about when this skill should apply.")
            }
            .disabled(fieldsLocked)
            Section {
                Picker("Invoked by", selection: $draft.mode) {
                    Text("Both").tag(SkillInvocationMode.both)
                    Text("Auto").tag(SkillInvocationMode.auto)
                    Text("Manual").tag(SkillInvocationMode.manual)
                }
                Toggle("Always apply", isOn: $draft.alwaysApply)
                TextField("Category", text: $draft.category)
            } footer: {
                Text(
                    "Auto lets the agent choose this skill when a task fits. Manual runs it only when you call it yourself. Both allows either."
                )
            }
            .disabled(fieldsLocked)
            Section("Instructions") {
                TextEditor(text: $draft.body)
                    .font(.system(.body, design: .monospaced))
                    .frame(minHeight: 240)
                    .accessibilityLabel("Instructions")
            }
            .disabled(fieldsLocked)
            if let skill {
                filesSection(skill)
            }
            if skill != nil, skill?.isExternallyManaged != true {
                Section {
                    Button("Delete skill", role: .destructive) { isConfirmingDelete = true }
                }
            }
        }
        .navigationTitle(skillID == nil ? "New skill" : (skill?.displayTitle ?? skill?.name ?? "Skill"))
        .navigationBarTitleDisplayMode(.inline)
        .interactiveDismissDisabled(isSaving || hasChanges)
        // A pushed editor with edits leaves only through the discard check.
        .navigationBarBackButtonHidden(skillID != nil && (hasChanges || isSaving))
        .toolbar {
            if skillID == nil || hasChanges || isSaving {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        if hasChanges { isConfirmingDiscard = true } else { dismiss() }
                    }
                    .disabled(isSaving)
                }
            }
            // Sharing manages access, not content, so it stays available
            // for synced skills whose fields are read-only.
            if canShare, skill != nil {
                ToolbarItem(placement: .secondaryAction) {
                    Button("Share", systemImage: "person.2") { isSharing = true }
                        .disabled(isSaving)
                }
            }
            ToolbarItem(placement: .confirmationAction) {
                if isSaving {
                    ProgressView()
                } else if skill?.isExternallyManaged != true {
                    Button(skillID == nil ? "Create" : "Save") { Task { await save() } }
                        .disabled(!hasChanges || isLoading || failedToLoad)
                }
            }
        }
        .sheet(isPresented: $isSharing) {
            if let skillID {
                ResourceShareView(
                    resourceType: .skill,
                    resourceID: skillID.rawValue,
                    resourceName: skill?.displayTitle ?? skill?.name ?? "Skill",
                    repository: repository,
                    onUnauthorized: onUnauthorized
                )
            }
        }
        .task(id: skillID) {
            if let skillID {
                canShare = await repository.canShareResource(.skill, id: skillID.rawValue)
            }
        }
        .confirmationDialog("Delete this skill?", isPresented: $isConfirmingDelete, titleVisibility: .visible) {
            Button("Delete", role: .destructive) { Task { await delete() } }
        } message: {
            Text("Agents and chats that use it will no longer have it.")
        }
        .confirmationDialog("Discard unsaved changes?", isPresented: $isConfirmingDiscard, titleVisibility: .visible) {
            Button("Discard", role: .destructive) { dismiss() }
        }
        .task { await load() }
        .fileImporter(isPresented: $isAddingFile, allowedContentTypes: [.item]) { result in
            guard case let .success(url) = result, let skill else { return }
            Task { await addFile(url, to: skill) }
        }
    }

    @ViewBuilder
    private func filesSection(_ skill: LibreChatSkillDTO) -> some View {
        let skillID = SkillID(rawValue: skill.id)
        let editable = !skill.isExternallyManaged
        Section("Files") {
            ForEach(files) { file in
                NavigationLink {
                    SkillFileView(
                        repository: repository,
                        skillID: skillID,
                        file: file,
                        isEditable: editable,
                        onUnauthorized: onUnauthorized,
                        onSaved: { await loadFiles(skillID) }
                    )
                } label: {
                    LabeledContent(file.relativePath) {
                        if let bytes = file.bytes {
                            Text(Int64(bytes).formatted(.byteCount(style: .file)))
                        }
                    }
                }
                .deleteDisabled(!editable)
            }
            .onDelete { offsets in
                let removed = offsets.map { files[$0] }
                Task { await deleteFiles(removed, from: skillID) }
            }
            if editable {
                Button("Add file") { isAddingFile = true }
            }
        }
    }

    private func loadFiles(_ skillID: SkillID) async {
        do {
            files = try await repository.skillFiles(skillID: skillID)
                .sorted { $0.relativePath.localizedStandardCompare($1.relativePath) == .orderedAscending }
        } catch {
            await handle(error, fallback: "This skill's files could not be loaded.")
        }
    }

    private func addFile(_ url: URL, to skill: LibreChatSkillDTO) async {
        let skillID = SkillID(rawValue: skill.id)
        do {
            try await repository.addSkillFile(skillID: skillID, from: url)
            await loadFiles(skillID)
        } catch {
            await handle(error, fallback: "The file could not be added.")
        }
    }

    private func deleteFiles(_ removed: [LibreChatSkillFileDTO], from skillID: SkillID) async {
        for file in removed {
            do {
                try await repository.deleteSkillFile(skillID: skillID, relativePath: file.relativePath)
            } catch {
                await handle(error, fallback: "The file could not be deleted.")
                break
            }
        }
        await loadFiles(skillID)
    }

    private var fieldsLocked: Bool {
        isLoading || isSaving || skill?.isExternallyManaged == true || failedToLoad
    }

    /// An existing skill that never loaded must not fall back to creating one.
    private var failedToLoad: Bool { skillID != nil && skill == nil && !isLoading }

    private var hasChanges: Bool {
        draft != (skill.map(SkillDraft.init(skill:)) ?? SkillDraft())
    }

    private func load() async {
        guard let skillID, skill == nil else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            let loaded = try await repository.skill(id: skillID)
            skill = loaded
            draft = SkillDraft(skill: loaded)
            await loadFiles(skillID)
        } catch {
            await handle(error, fallback: "This skill could not be loaded.")
        }
    }

    private func save() async {
        if let message = draft.validationMessage {
            errorMessage = message
            return
        }
        isSaving = true
        defer { isSaving = false }
        errorMessage = nil
        do {
            if skillID == nil {
                _ = try await repository.createSkill(draft)
                await onChange()
                dismiss()
            } else if let skill {
                let saved = try await repository.updateSkill(skill, with: draft)
                self.skill = saved
                draft = SkillDraft(skill: saved)
                await onChange()
            }
        } catch {
            await handle(error, fallback: "The skill could not be saved.")
        }
    }

    private func delete() async {
        guard let skill else { return }
        isSaving = true
        defer { isSaving = false }
        do {
            try await repository.deleteSkill(id: SkillID(rawValue: skill.id))
            await onChange()
            dismiss()
        } catch {
            await handle(error, fallback: "The skill could not be deleted.")
        }
    }

    private func handle(_ error: Error, fallback: String) async {
        if error.isUnauthorized {
            await onUnauthorized()
            return
        }
        if case let LibreChatProtocolError.httpStatus(status, message, _) = error {
            switch status {
            case 403: errorMessage = message ?? "You do not have permission to change this skill."
            case 409 where message == "skill_version_conflict":
                errorMessage = "This skill changed since you opened it. Go back and open it again."
            default: errorMessage = message ?? fallback
            }
            return
        }
        errorMessage = fallback
    }
}
