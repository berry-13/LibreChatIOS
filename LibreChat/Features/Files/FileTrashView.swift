import LibreChatProtocol
import SwiftUI

/// The web's Files > Trash: files moved to Trash, each restorable until the
/// server purges it, or deletable for good right away.
struct FileTrashView: View {
    let repository: LibreChatRepository?
    let isOffline: @MainActor () -> Bool
    let onUnauthorized: @MainActor () async -> Void
    /// Reloads the library after a file comes back.
    let onRestored: @MainActor () -> Void

    @State private var files: [TrashedFileDTO]?
    @State private var nextCursor: String?
    @State private var isLoadingMore = false
    /// Bumped by every reload so a later page requested before it cannot be
    /// appended to the refreshed first page.
    @State private var listRevision = 0
    @State private var busyIDs: Set<String> = []
    @State private var pendingPurge: TrashedFileDTO?
    @State private var errorMessage: String?

    var body: some View {
        List {
            if let errorMessage {
                Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.red)
            }
            if let files {
                if files.isEmpty {
                    ContentUnavailableView("Trash is empty.", systemImage: "trash")
                        .listRowSeparator(.hidden)
                }
                ForEach(files) { file in
                    row(file)
                }
                if nextCursor != nil {
                    HStack {
                        Spacer()
                        ProgressView()
                        Spacer()
                    }
                    // Keyed to the list and cursor: a short page leaves this row on
                    // screen, and the next page must still be requested.
                    .task(id: "\(listRevision)|\(nextCursor ?? "")") { await loadMore() }
                }
            } else if errorMessage == nil {
                SkeletonListView(count: 5, horizontalPadding: 0, accessibilityLabel: "Loading Trash…")
                    .listRowSeparator(.hidden)
            }
        }
        .navigationTitle("Trash")
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await reload() }
        .task { if files == nil { await reload() } }
        .confirmationDialog(
            "Permanently delete \(pendingPurge?.displayName ?? "this file")? This cannot be undone.",
            isPresented: Binding(get: { pendingPurge != nil }, set: { if !$0 { pendingPurge = nil } }),
            titleVisibility: .visible,
            presenting: pendingPurge
        ) { file in
            Button("Delete permanently", role: .destructive) { Task { await purge(file) } }
        }
    }

    private func row(_ file: TrashedFileDTO) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(file.displayName)
                    .lineLimit(1)
                if let date = file.purgeDate {
                    Text("Deletes \(date.formatted(date: .abbreviated, time: .omitted))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer()
            if busyIDs.contains(file.id) { ProgressView() }
        }
        .swipeActions(edge: .trailing) {
            Button("Delete permanently", systemImage: "trash", role: .destructive) { pendingPurge = file }
            Button("Restore", systemImage: "arrow.uturn.backward") { Task { await restore(file) } }
                .tint(.accentColor)
        }
        .contextMenu {
            Button("Restore", systemImage: "arrow.uturn.backward") { Task { await restore(file) } }
            Button("Delete permanently", systemImage: "trash", role: .destructive) { pendingPurge = file }
        }
        .disabled(busyIDs.contains(file.id) || isOffline())
    }

    private func reload() async {
        guard let repository, !isOffline() else {
            errorMessage = "Reconnect to see Trash."
            return
        }
        listRevision += 1
        let revision = listRevision
        isLoadingMore = false
        do {
            let page = try await repository.trashedFiles(cursor: nil)
            guard revision == listRevision else { return }
            files = page.files
            nextCursor = page.nextCursor
            errorMessage = nil
        } catch {
            await handle(error)
        }
    }

    private func loadMore() async {
        guard let repository, let cursor = nextCursor, !isLoadingMore else { return }
        let revision = listRevision
        isLoadingMore = true
        defer { if revision == listRevision { isLoadingMore = false } }
        do {
            let page = try await repository.trashedFiles(cursor: cursor)
            guard revision == listRevision, cursor == nextCursor else { return }
            let known = Set((files ?? []).map(\.id))
            files = (files ?? []) + page.files.filter { !known.contains($0.id) }
            nextCursor = page.nextCursor
        } catch {
            guard revision == listRevision else { return }
            nextCursor = nil
            await handle(error)
        }
    }

    private func restore(_ file: TrashedFileDTO) async {
        await change(file) { try await $0.restoreTrashedFile(id: file.id) }
        onRestored()
    }

    private func purge(_ file: TrashedFileDTO) async {
        await change(file) { try await $0.purgeTrashedFile(id: file.id) }
    }

    /// Either action removes the row; a 404 means another device already did.
    private func change(
        _ file: TrashedFileDTO,
        _ operation: (LibreChatRepository) async throws -> Void
    ) async {
        guard let repository, busyIDs.insert(file.id).inserted else { return }
        defer { busyIDs.remove(file.id) }
        do {
            try await operation(repository)
            files?.removeAll { $0.id == file.id }
            errorMessage = nil
        } catch LibreChatProtocolError.httpStatus(404, _, _) {
            files?.removeAll { $0.id == file.id }
        } catch {
            await handle(error)
            if errorMessage == nil { errorMessage = "Some files could not be updated. Try again." }
        }
    }

    private func handle(_ error: Error) async {
        if error is CancellationError { return }
        if error.isUnauthorized {
            await onUnauthorized()
            return
        }
        errorMessage = error.userFacingMessage
    }
}
