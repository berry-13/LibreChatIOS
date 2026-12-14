import LibreChatDomain
import LibreChatProtocol
import SwiftUI
import UniformTypeIdentifiers

/// The skills this account can see, as on the web's Skills page: search,
/// open one to read or edit it, and create a new one when the role allows.
struct SkillsView: View {
    let repository: LibreChatRepository
    let onUnauthorized: @MainActor () async -> Void

    @State private var skills: [LibreChatSkillSummaryDTO] = []
    @State private var nextCursor: String?
    @State private var search = ""
    @State private var permissions = SkillPermissions()
    @State private var isLoading = false
    @State private var errorMessage: String?
    @State private var isCreating = false
    @State private var isImporting = false
    /// Bumped on every reload so a late page from an older query is dropped.
    @State private var revision = 0

    var body: some View {
        List {
            if let errorMessage {
                Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.red)
            }
            ForEach(skills, id: \.id) { skill in
                if let id = skill.id {
                    NavigationLink {
                        SkillEditorView(
                            repository: repository,
                            skillID: SkillID(rawValue: id),
                            onUnauthorized: onUnauthorized,
                            onChange: { await reload() }
                        )
                    } label: {
                        SkillRow(skill: skill)
                    }
                }
            }
            if nextCursor != nil {
                ProgressView()
                    .frame(maxWidth: .infinity)
                    .task(id: "\(revision)|\(nextCursor ?? "")") { await loadMore() }
            } else if skills.isEmpty, !isLoading, errorMessage == nil {
                Text(search.isEmpty ? "No skills yet." : "No skills match your search.")
                    .foregroundStyle(.secondary)
            }
        }
        .navigationTitle("Skills")
        .searchable(text: $search)
        .task(id: search) { await reload() }
        .refreshable { await reload() }
        .toolbar {
            if permissions.create {
                ToolbarItem(placement: .primaryAction) {
                    Menu {
                        Button { isCreating = true } label: { Label("New skill", systemImage: "square.and.pencil") }
                        Button { isImporting = true } label: { Label("Import skill", systemImage: "square.and.arrow.down") }
                    } label: {
                        Label("Add skill", systemImage: "plus")
                    }
                }
            }
        }
        .sheet(isPresented: $isCreating) {
            NavigationStack {
                SkillEditorView(
                    repository: repository,
                    skillID: nil,
                    onUnauthorized: onUnauthorized,
                    onChange: { await reload() }
                )
            }
        }
        .task { permissions = (try? await repository.skillPermissions()) ?? SkillPermissions() }
        .fileImporter(
            isPresented: $isImporting,
            allowedContentTypes: [UTType(filenameExtension: "md"), .zip, UTType(filenameExtension: "skill")]
                .compactMap { $0 }
        ) { result in
            guard case let .success(url) = result else { return }
            Task { await importSkill(from: url) }
        }
    }

    private func reload() async {
        revision &+= 1
        let current = revision
        isLoading = true
        defer { if current == revision { isLoading = false } }
        do {
            let page = try await repository.skillLibraryPage(search: search, cursor: nil)
            guard current == revision else { return }
            skills = page.skills
            nextCursor = page.hasMore == true ? page.after : nil
            errorMessage = nil
        } catch {
            guard current == revision else { return }
            await handle(error)
        }
    }

    private func importSkill(from url: URL) async {
        do {
            try await repository.importSkill(from: url)
            await reload()
        } catch {
            if error.isUnauthorized {
                await onUnauthorized()
            } else if case let LibreChatProtocolError.httpStatus(_, message?, _) = error {
                errorMessage = message
            } else {
                errorMessage = "The skill could not be imported."
            }
        }
    }

    private func loadMore() async {
        guard let cursor = nextCursor else { return }
        let current = revision
        do {
            let page = try await repository.skillLibraryPage(search: search, cursor: cursor)
            guard current == revision, cursor == nextCursor else { return }
            let known = Set(skills.compactMap(\.id))
            skills += page.skills.filter { $0.id.map { !known.contains($0) } ?? false }
            nextCursor = page.hasMore == true ? page.after : nil
        } catch {
            guard current == revision else { return }
            nextCursor = nil
            await handle(error)
        }
    }

    private func handle(_ error: Error) async {
        if error.isUnauthorized {
            await onUnauthorized()
        } else {
            errorMessage = "Skills could not be loaded."
        }
    }
}

private struct SkillRow: View {
    let skill: LibreChatSkillSummaryDTO

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(skill.displayTitle?.nonEmptyTrimmed ?? skill.name ?? "")
                .font(.body)
            if let description = skill.description?.nonEmptyTrimmed {
                Text(description)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
        }
    }
}

private extension String {
    var nonEmptyTrimmed: String? {
        let trimmed = trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
