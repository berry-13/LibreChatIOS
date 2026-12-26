import LibreChatDomain
import LibreChatProtocol
import SwiftUI

/// The web's Session panel: the subagents a chat dispatched and its
/// background tool tasks, with stopping where the deployment allows it.
struct SessionActivitySheet: View {
    let conversationID: ConversationID
    let repository: LibreChatRepository
    let onUnauthorized: @MainActor () async -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var subagents: [ParentSubagentSummaryDTO]?
    @State private var tasks: BackgroundTaskIndexDTO?
    @State private var loadFailed = false
    @State private var stopFailed = false
    @State private var stopping: Set<String> = []

    var body: some View {
        NavigationStack {
            List {
                if loadFailed {
                    Label(
                        "Could not load all tasks. The list may be incomplete. Try again.",
                        systemImage: "exclamationmark.triangle.fill"
                    )
                    .foregroundStyle(.red)
                }
                if let subagents, !subagents.isEmpty {
                    Section("Subagents") {
                        ForEach(subagents) { child in
                            NavigationLink {
                                SubagentThreadView(
                                    conversationID: conversationID,
                                    child: child,
                                    repository: repository,
                                    onUnauthorized: onUnauthorized
                                )
                            } label: {
                                SubagentRow(child: child)
                            }
                        }
                    }
                }
                if let tasks, !tasks.tasks.isEmpty {
                    backgroundTasksSection(tasks)
                }
                if isEmpty {
                    ContentUnavailableView(
                        "Nothing here yet",
                        systemImage: "square.stack.3d.up",
                        description: Text("Subagents and background tasks from this chat will show up here.")
                    )
                    .listRowSeparator(.hidden)
                }
                if subagents == nil, tasks == nil, !loadFailed {
                    ProgressView().frame(maxWidth: .infinity)
                }
            }
            .navigationTitle("Session")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .refreshable { await load() }
            .task { await load() }
        }
    }

    private var isEmpty: Bool {
        guard let subagents, let tasks else { return false }
        return subagents.isEmpty && tasks.tasks.isEmpty
    }

    @ViewBuilder
    private func backgroundTasksSection(_ index: BackgroundTaskIndexDTO) -> some View {
        let running = index.tasks.filter { $0.isRunning && !$0.cancellationRequested }
        Section {
            ForEach(index.tasks) { task in
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(task.toolName).lineLimit(1)
                        Text(task.statusLabel)
                            .font(.caption)
                            .foregroundStyle(task.status == "error" ? Color.red : Color.secondary)
                    }
                    Spacer()
                    if index.cancellable, task.isRunning, !task.cancellationRequested {
                        Button("Stop task") { Task { await stop([task.taskId]) } }
                            .buttonStyle(.bordered)
                            .disabled(stopping.contains(task.taskId))
                    }
                }
            }
            if index.cancellable, running.count > 1 {
                Button("Stop all running tasks", role: .destructive) {
                    Task { await stop(nil) }
                }
                .disabled(!stopping.isEmpty)
            }
        } header: {
            Text("Background tasks")
        } footer: {
            VStack(alignment: .leading, spacing: 4) {
                if stopFailed { Text("Could not stop some tasks. Try again.").foregroundStyle(.red) }
                if !index.cancellable, index.tasks.contains(where: \.isRunning) {
                    Text("Stopping background tools is not enabled on this server")
                }
                if index.complete == false {
                    Text("Some background results may not be shown. Check again later.")
                }
            }
        }
    }

    private func load() async {
        loadFailed = false
        let loadedChildren = await fetch { try await repository.subagentThreads(conversationID: conversationID).children }
        let loadedIndex = await fetch { try await repository.backgroundTasks(conversationID: conversationID) }
        // A deployment without either surface answers 404: that list is just empty.
        switch loadedChildren {
        case let .success(value): subagents = value ?? []
        case .failure: loadFailed = true
        }
        switch loadedIndex {
        case let .success(value):
            tasks = value ?? BackgroundTaskIndexDTO(tasks: [], complete: true, cancellable: false)
        case .failure: loadFailed = true
        }
    }

    private func fetch<T: Sendable>(_ operation: () async throws -> T) async -> Result<T?, Error> {
        do {
            return .success(try await operation())
        } catch let LibreChatProtocolError.httpStatus(status, _, _) where status == 404 || status == 403 {
            return .success(nil)
        } catch {
            if error.isUnauthorized { await onUnauthorized() }
            return .failure(error)
        }
    }

    private func stop(_ taskIDs: [String]?) async {
        let ids = taskIDs ?? (tasks?.tasks.filter(\.isRunning).map(\.taskId) ?? [])
        stopping.formUnion(ids)
        defer { stopping.subtract(ids) }
        stopFailed = false
        do {
            let response = try await repository.cancelBackgroundTasks(conversationID: conversationID, taskIDs: taskIDs)
            stopFailed = response.results.contains { $0.status == "unavailable" }
        } catch {
            if error.isUnauthorized { await onUnauthorized() }
            stopFailed = true
        }
        await load()
    }
}

private struct SubagentRow: View {
    let child: ParentSubagentSummaryDTO

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(child.title.isEmpty ? child.subagentType : child.title).lineLimit(1)
                Text(child.subagentType)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer()
            if child.isActive { ProgressView().controlSize(.small) }
            Text(child.statusLabel)
                .font(.caption)
                .foregroundStyle(child.status == "failed" ? Color.red : Color.secondary)
        }
    }
}

/// A subagent's own conversation, read through the chat that dispatched it.
private struct SubagentThreadView: View {
    let conversationID: ConversationID
    let child: ParentSubagentSummaryDTO
    let repository: LibreChatRepository
    let onUnauthorized: @MainActor () async -> Void

    @State private var messages: [ChatMessage]?
    @State private var earlier: String?
    @State private var isLoadingEarlier = false
    @State private var errorMessage: String?
    @State private var citationSelection: CitationSheetSelection?
    @State private var artifactSelection: ArtifactWorkspaceSelection?
    @State private var generatedFileSelection: GeneratedFileSheetSelection?

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 16) {
                if earlier != nil {
                    Button(isLoadingEarlier ? "Loading…" : "Load earlier messages") {
                        Task { await loadEarlier() }
                    }
                    .disabled(isLoadingEarlier)
                    .frame(maxWidth: .infinity)
                }
                if let errorMessage {
                    Label(errorMessage, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red)
                }
                if let messages {
                    if messages.isEmpty {
                        Text("No messages yet.").foregroundStyle(.secondary)
                    }
                    ForEach(messages) { message in
                        MessageRow(
                            message: message,
                            isStreaming: false,
                            onCitationSelected: { citationSelection = $0 },
                            onArtifactSelected: { artifactSelection = $0 },
                            onGeneratedFileSelected: { generatedFileSelection = $0 },
                            allowsArtifactEditing: false
                        )
                    }
                } else if errorMessage == nil {
                    ProgressView().frame(maxWidth: .infinity)
                }
            }
            .padding()
        }
        .navigationTitle(child.title.isEmpty ? child.subagentType : child.title)
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await loadLatest() }
        .pictureViewer()
        .task { if messages == nil { await loadLatest() } }
        // Outputs open read-only: a subagent's thread is not edited from here.
        .sheet(item: $citationSelection) { CitationSourceSheet(selection: $0) }
        .navigationDestination(item: $artifactSelection) { selection in
            ArtifactWorkspaceView(selection: selection, canEditNow: { false })
        }
        .sheet(item: $generatedFileSelection) { selection in
            GeneratedFileSheetView(
                selection: selection,
                currentFile: selection.file,
                refresh: { file in try await authorized { try await repository.refreshGeneratedFile(file) } },
                download: { file in try await authorized { try await repository.downloadGeneratedFile(file) } }
            )
        }
    }

    private func authorized<T>(_ operation: () async throws -> T) async throws -> T {
        do {
            return try await operation()
        } catch {
            if error.isUnauthorized { await onUnauthorized() }
            throw error
        }
    }

    private func loadLatest() async {
        do {
            let page = try await repository.subagentThreadMessages(
                conversationID: conversationID,
                threadID: child.threadId,
                cursor: nil
            )
            messages = page.messages
            earlier = page.earlier
            errorMessage = nil
        } catch {
            await handle(error)
        }
    }

    private func loadEarlier() async {
        guard let cursor = earlier, !isLoadingEarlier else { return }
        isLoadingEarlier = true
        defer { isLoadingEarlier = false }
        do {
            let page = try await repository.subagentThreadMessages(
                conversationID: conversationID,
                threadID: child.threadId,
                cursor: cursor
            )
            guard cursor == earlier else { return }
            let known = Set((messages ?? []).map(\.id))
            messages = page.messages.filter { !known.contains($0.id) } + (messages ?? [])
            earlier = page.earlier
        } catch {
            await handle(error)
        }
    }

    private func handle(_ error: Error) async {
        if error.isUnauthorized {
            await onUnauthorized()
        } else {
            errorMessage = "Could not load this subagent's messages."
        }
    }
}
