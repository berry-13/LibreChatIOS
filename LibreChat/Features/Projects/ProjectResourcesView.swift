import LibreChatDomain
import LibreChatProtocol
import SwiftUI
import UniformTypeIdentifiers

/// Edits a project's workspace instructions. The save names the revision it
/// was based on, so an edit made elsewhere meanwhile is refused, not lost.
struct ProjectInstructionsView: View {
    let model: ProjectDetailModel
    let repository: LibreChatRepository
    let onUnauthorized: @MainActor () async -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var draft = ""
    /// The revision `draft` was loaded from; a save is checked against it.
    @State private var baseRevision: Int?
    @State private var baseInstructions = ""
    @State private var limit = 16_000
    @State private var isSaving = false
    @State private var error: String?
    /// The editor stays locked until the draft and its revision are loaded,
    /// so nothing typed meanwhile is replaced.
    @State private var isLoaded = false
    @State private var loadError: String?

    private var trimmed: String { draft.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var isTooLong: Bool { trimmed.utf16.count > limit }

    var body: some View {
        Form {
            Section {
                TextEditor(text: $draft)
                    .frame(minHeight: 220)
                    .disabled(!isLoaded || isSaving)
                    .overlay { if !isLoaded, loadError == nil { ProgressView() } }
                    .accessibilityLabel("Workspace instructions")
            } header: {
                Text("Workspace instructions")
            } footer: {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Set the tone, goals, or background for chats in this project. Platform and safety rules still apply.")
                    Text("Used for new messages in this project. Changes won't rewrite earlier messages.")
                    Text("\(trimmed.utf16.count) / \(limit)")
                        .monospacedDigit()
                        .foregroundStyle(isTooLong ? .red : .secondary)
                }
            }
            if let loadError {
                Section {
                    Text(loadError).foregroundStyle(.red)
                    Button("Try again") { Task { await loadInstructions() } }
                }
            }
            if let error {
                Text(error).foregroundStyle(.red)
            }
        }
        .navigationTitle("Instructions")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                if isSaving {
                    ProgressView()
                } else {
                    Button("Save") { Task { await save() } }
                        .disabled(!isLoaded || !model.canMutate || isTooLong || trimmed == baseInstructions)
                }
            }
        }
        .task { await loadInstructions() }
    }

    /// Editing starts only from a successful read of the project itself; a
    /// list summary or a failed refresh may lack the stored instructions.
    private func loadInstructions() async {
        loadError = nil
        limit = await repository.projectLimits.maxInstructionsLength
        do {
            let project = try await repository.project(id: model.project.id)
            baseInstructions = project.instructions ?? ""
            baseRevision = project.contextRevision
            draft = baseInstructions
            isLoaded = true
        } catch is CancellationError {
            return
        } catch {
            if error.isUnauthorized {
                await onUnauthorized()
            } else {
                loadError = "Could not load project instructions."
            }
        }
    }

    private func save() async {
        isSaving = true
        defer { isSaving = false }
        error = nil
        do {
            _ = try await repository.updateProject(
                id: model.project.id,
                input: UpdateChatProjectInput(
                    instructions: trimmed,
                    contextRevision: baseRevision
                )
            )
            await model.reload()
            dismiss()
        } catch {
            if error.isUnauthorized {
                await onUnauthorized()
            } else if ChatProjectErrors.isConflict(error) {
                // Keep the draft. Saving again after this notice deliberately
                // replaces the newer version, as on the web.
                self.error = "This project was changed in another session. Review the latest version, then save again."
                if let fresh = try? await repository.project(id: model.project.id) {
                    baseInstructions = fresh.instructions ?? ""
                    baseRevision = fresh.contextRevision
                }
                await model.reload()
            } else {
                self.error = "Could not save project instructions."
            }
        }
    }
}

/// A project's reference files: what is attached, whether each is still
/// usable, and adding or removing them.
struct ProjectFilesView: View {
    let model: ProjectDetailModel
    let repository: LibreChatRepository
    let onUnauthorized: @MainActor () async -> Void

    @State private var files: [ChatProjectFile] = []
    @State private var isLoading = true
    @State private var loadError: String?
    @State private var actionError: String?
    @State private var limits = ChatProjectLimits(nil)
    @State private var isPicking = false
    /// Bumped by every load and association change, so an older response
    /// cannot restore a file that was just removed.
    @State private var loadRevision = 0
    @State private var canUpload = false
    @State private var isImporting = false
    @State private var uploads: [ProjectUploadItem] = []

    private var pendingCount: Int { uploads.filter { $0.failure == nil }.count }
    private var hasCapacity: Bool { files.count + pendingCount < limits.maxFiles }

    var body: some View {
        List {
            if isLoading && files.isEmpty {
                HStack { Spacer(); ProgressView(); Spacer() }
                    .listRowSeparator(.hidden)
            } else if let loadError, files.isEmpty {
                ContentUnavailableView {
                    Label("Could not load project files", systemImage: "doc.badge.ellipsis")
                } description: {
                    Text(loadError)
                } actions: {
                    Button("Try again") { Task { await load() } }
                }
                .listRowSeparator(.hidden)
            } else {
                Section {
                    if files.isEmpty {
                        Text("No files yet.")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(uploads) { item in
                        ProjectUploadRow(item: item) {
                            uploads.removeAll { $0.id == item.id }
                        }
                    }
                    ForEach(files) { file in
                        ProjectFileRow(file: file)
                            .swipeActions {
                                Button("Remove", role: .destructive) {
                                    Task { await remove(file) }
                                }
                                .disabled(!model.canMutate)
                            }
                    }
                } header: {
                    Text("\(files.count) of \(limits.maxFiles)")
                } footer: {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("When File Search is enabled, chats can use relevant excerpts rather than whole files.")
                        Text("Removing a file affects future messages, not chat history.")
                    }
                }
            }
            if let actionError {
                Label(actionError, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.red)
            }
        }
        .navigationTitle("Files")
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await load() }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu("Add files", systemImage: "plus") {
                    if canUpload {
                        Button("Upload from device", systemImage: "square.and.arrow.up") { isImporting = true }
                    }
                    Button("Choose existing file", systemImage: "link") { isPicking = true }
                }
                .disabled(!model.canMutate || !hasCapacity)
                .accessibilityIdentifier("project-add-files")
            }
        }
        .task {
            limits = await repository.projectLimits
            async let allowed = repository.canUploadProjectFiles()
            await load()
            canUpload = await allowed
        }
        .fileImporter(isPresented: $isImporting, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
            guard case let .success(urls) = result else { return }
            startUploads(urls)
        }
        .sheet(isPresented: $isPicking) {
            ProjectAvailableFilesSheet(
                projectID: model.project.id,
                repository: repository,
                onUnauthorized: onUnauthorized,
                canAddMore: { hasCapacity },
                add: add
            )
        }
    }

    private func load() async {
        loadRevision &+= 1
        let revision = loadRevision
        isLoading = true
        defer { if revision == loadRevision { isLoading = false } }
        do {
            let loaded = try await repository.projectFiles(id: model.project.id)
            guard revision == loadRevision else { return }
            files = loaded
            loadError = nil
        } catch {
            if error.isUnauthorized {
                await onUnauthorized()
            } else if !(error is CancellationError), revision == loadRevision {
                loadError = error.userFacingMessage
            }
        }
    }

    /// The web's `handleUploadChange`: files that break a project limit are
    /// refused up front and take no capacity; the rest fill what is left.
    private func startUploads(_ urls: [URL]) {
        var capacity = max(0, limits.maxFiles - files.count - pendingCount)
        for url in urls {
            let filename = url.lastPathComponent
            // Picked files outside the sandbox can be read only inside their scope.
            let scoped = url.startAccessingSecurityScopedResource()
            let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentTypeKey])
            if scoped { url.stopAccessingSecurityScopedResource() }
            let mimeType = values?.contentType?.preferredMIMEType
                ?? UTType(filenameExtension: url.pathExtension)?.preferredMIMEType
                ?? "application/octet-stream"
            guard let size = values?.fileSize else {
                uploads.append(ProjectUploadItem(filename: filename, failure: "An error occurred while uploading the file."))
                continue
            }
            if let refusal = limits.refusal(byteCount: Int64(size), mimeType: mimeType) {
                uploads.append(ProjectUploadItem(filename: filename, failure: refusal))
                continue
            }
            guard capacity > 0 else { continue }
            capacity -= 1
            let item = ProjectUploadItem(filename: filename)
            uploads.append(item)
            Task { await upload(item, from: url, mimeType: mimeType) }
        }
    }

    private func upload(_ item: ProjectUploadItem, from url: URL, mimeType: String) async {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let fileID: String
        do {
            fileID = try await repository.uploadProjectSearchFile(
                at: url,
                filename: item.filename,
                mimeType: mimeType,
                progress: { _ in }
            )
        } catch {
            if error.isUnauthorized { await onUnauthorized(); return }
            var message = "An error occurred while uploading the file."
            if case let LibreChatProtocolError.httpStatus(_, serverMessage?, _) = error,
               !serverMessage.trimmingCharacters(in: .whitespaces).isEmpty {
                message = serverMessage
            }
            fail(item, message)
            return
        }
        do {
            _ = try await repository.addProjectFile(id: model.project.id, fileID: fileID)
            uploads.removeAll { $0.id == item.id }
            await load()
            await model.reload()
        } catch {
            if error.isUnauthorized { await onUnauthorized(); return }
            fail(item, ChatProjectErrors.addFileMessage(error, limits: limits))
        }
    }

    private func fail(_ item: ProjectUploadItem, _ message: String) {
        guard let index = uploads.firstIndex(where: { $0.id == item.id }) else { return }
        uploads[index].failure = message
    }

    /// Returns the message to show when the add was refused.
    private func add(_ file: ChatProjectFile) async -> String? {
        do {
            _ = try await repository.addProjectFile(id: model.project.id, fileID: file.fileID)
            actionError = nil
            await load()
            await model.reload()
            return nil
        } catch {
            if error.isUnauthorized {
                await onUnauthorized()
                return nil
            }
            return ChatProjectErrors.addFileMessage(error, limits: limits)
        }
    }

    private func remove(_ file: ChatProjectFile) async {
        do {
            _ = try await repository.removeProjectFile(id: model.project.id, fileID: file.fileID)
            loadRevision &+= 1
            isLoading = false
            actionError = nil
            files.removeAll { $0.fileID == file.fileID }
            await model.reload()
        } catch {
            if error.isUnauthorized {
                await onUnauthorized()
            } else {
                actionError = "Could not remove this file from the project."
            }
        }
    }
}

struct ProjectUploadItem: Identifiable, Equatable {
    let id = UUID()
    let filename: String
    var failure: String?
}

private struct ProjectUploadRow: View {
    let item: ProjectUploadItem
    let dismiss: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            if item.failure == nil {
                ProgressView()
            } else {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.red)
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(item.filename).lineLimit(1)
                Text(item.failure ?? "Processing")
                    .font(.caption)
                    .foregroundStyle(item.failure == nil ? Color.secondary : Color.red)
            }
            if item.failure != nil {
                Spacer(minLength: 0)
                Button("Dismiss", systemImage: "xmark", action: dismiss)
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

private struct ProjectFileRow: View {
    let file: ChatProjectFile

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: file.isAvailable ? "doc.text" : "doc.badge.ellipsis")
                .foregroundStyle(file.isAvailable ? Color.accentColor : .secondary)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(file.filename ?? "Unavailable file")
                    .lineLimit(1)
                HStack(spacing: 6) {
                    if let bytes = file.bytes {
                        Text(ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file))
                    }
                    Text(file.isAvailable ? "Ready" : "Unavailable")
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// The caller's own files that are not yet in the project, searchable and paged.
private struct ProjectAvailableFilesSheet: View {
    let projectID: ProjectID
    let repository: LibreChatRepository
    let onUnauthorized: @MainActor () async -> Void
    let canAddMore: () -> Bool
    let add: (ChatProjectFile) async -> String?

    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var files: [ChatProjectFile] = []
    @State private var nextCursor: String?
    @State private var isLoading = false
    @State private var revision = 0
    @State private var added: Set<String> = []
    @State private var adding: String?
    @State private var error: String?

    var body: some View {
        NavigationStack {
            List {
                if files.isEmpty && !isLoading {
                    ContentUnavailableView(
                        query.isEmpty ? "No files to add" : "No matching files",
                        systemImage: "doc",
                        description: Text("Files you upload in chats appear here.")
                    )
                    .listRowSeparator(.hidden)
                }
                ForEach(files) { file in
                    Button {
                        Task { await choose(file) }
                    } label: {
                        HStack {
                            ProjectFileRow(file: file)
                            Spacer()
                            if adding == file.fileID {
                                ProgressView()
                            } else if added.contains(file.fileID) {
                                Image(systemName: "checkmark.circle.fill")
                                    .foregroundStyle(Color.accentColor)
                                    .accessibilityLabel("Added")
                            }
                        }
                    }
                    .buttonStyle(.plain)
                    .disabled(adding != nil || added.contains(file.fileID))
                    .task {
                        if file.fileID == files.last?.fileID, nextCursor != nil { await loadPage(reset: false) }
                    }
                }
                if isLoading {
                    HStack { Spacer(); ProgressView(); Spacer() }
                        .listRowSeparator(.hidden)
                }
                if let error {
                    Text(error).foregroundStyle(.red)
                }
            }
            .navigationTitle("Add files")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $query, prompt: "Search files")
            .task(id: query) {
                try? await Task.sleep(for: .milliseconds(300))
                guard !Task.isCancelled else { return }
                await loadPage(reset: true)
            }
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }

    private func loadPage(reset: Bool) async {
        if reset {
            revision += 1
            nextCursor = nil
        } else if isLoading {
            return
        }
        let expected = revision
        let search = query
        isLoading = true
        defer { if expected == revision { isLoading = false } }
        do {
            let page = try await repository.availableProjectFiles(
                id: projectID,
                search: search,
                cursor: reset ? nil : nextCursor
            )
            guard expected == revision else { return }
            files = reset ? page.files : files + page.files.filter { new in !files.contains { $0.fileID == new.fileID } }
            nextCursor = page.nextCursor
            error = nil
        } catch {
            guard expected == revision else { return }
            if error.isUnauthorized {
                await onUnauthorized()
            } else if !(error is CancellationError) {
                self.error = error.userFacingMessage
            }
        }
    }

    private func choose(_ file: ChatProjectFile) async {
        guard canAddMore() else {
            error = "The project is at its file limit."
            return
        }
        adding = file.fileID
        defer { adding = nil }
        if let message = await add(file) {
            error = message
        } else {
            added.insert(file.fileID)
            error = nil
        }
    }
}
