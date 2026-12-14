import LibreChatDomain
import LibreChatProtocol
import SwiftUI

struct FileCatalogPickerPresentation: Identifiable {
    let id = UUID()
}

/// Files already uploaded, to attach again without re-uploading, as in the
/// web composer's file library: searchable, filtered by kind, newest first.
struct FileCatalogPicker: View {
    let repository: LibreChatRepository
    let onUnauthorized: @MainActor () async -> Void
    let onPick: (UploadedFile) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var search = ""
    @State private var view: LibreChatFileCatalogAPI.View = .all
    @State private var files: [UploadedFile]?
    @State private var nextCursor: String?
    @State private var errorMessage: String?
    /// Bumped by every new query so a page of an earlier one is never shown.
    @State private var revision = 0

    var body: some View {
        NavigationStack {
            List {
                Picker("Show", selection: $view) {
                    Text("All").tag(LibreChatFileCatalogAPI.View.all)
                    Text("Images").tag(LibreChatFileCatalogAPI.View.images)
                    Text("Documents").tag(LibreChatFileCatalogAPI.View.documents)
                }
                .pickerStyle(.segmented)
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets())

                if let errorMessage {
                    Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.red)
                }
                if let files {
                    if files.isEmpty, errorMessage == nil {
                        ContentUnavailableView(
                            search.isEmpty ? "No files yet." : "No matching files.",
                            systemImage: "doc"
                        )
                        .listRowSeparator(.hidden)
                    }
                    ForEach(files) { file in
                        Button {
                            onPick(file)
                            dismiss()
                        } label: {
                            FileCatalogRow(file: file)
                        }
                        .foregroundStyle(.primary)
                    }
                    if nextCursor != nil {
                        HStack {
                            Spacer()
                            ProgressView()
                            Spacer()
                        }
                        .task(id: "\(revision)|\(nextCursor ?? "")") { await loadMore() }
                    }
                } else if errorMessage == nil {
                    ProgressView().frame(maxWidth: .infinity)
                }
            }
            .searchable(text: $search, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search files")
            .navigationTitle("Your files")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
            .task(id: "\(view.rawValue)|\(search)") {
                // Typing settles before a request goes out.
                if !search.isEmpty {
                    do { try await Task.sleep(for: .milliseconds(300)) } catch { return }
                }
                await reload()
            }
        }
    }

    private var query: String { search.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }

    private func reload() async {
        revision += 1
        let current = revision
        do {
            let page = try await repository.fileCatalogPage(search: query, view: view, cursor: nil)
            guard current == revision else { return }
            files = page.files
            nextCursor = page.nextCursor
            errorMessage = nil
        } catch {
            guard current == revision, !(error is CancellationError) else { return }
            await handle(error)
        }
    }

    private func loadMore() async {
        guard let cursor = nextCursor else { return }
        let current = revision
        do {
            let page = try await repository.fileCatalogPage(search: query, view: view, cursor: cursor)
            guard current == revision, cursor == nextCursor else { return }
            let known = Set((files ?? []).map(\.id))
            files = (files ?? []) + page.files.filter { !known.contains($0.id) }
            nextCursor = page.nextCursor
        } catch {
            guard current == revision, !(error is CancellationError) else { return }
            nextCursor = nil
            await handle(error)
        }
    }

    private func handle(_ error: Error) async {
        if error.isUnauthorized {
            await onUnauthorized()
        } else {
            errorMessage = "Could not load your files."
        }
    }
}

private struct FileCatalogRow: View {
    let file: UploadedFile

    var body: some View {
        Label {
            VStack(alignment: .leading, spacing: 2) {
                Text(file.filename)
                    .lineLimit(1)
                    .truncationMode(.middle)
                if let bytes = file.bytes, bytes > 0 {
                    Text(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        } icon: {
            Image(systemName: file.mimeType?.hasPrefix("image/") == true ? "photo" : "doc.text")
                .foregroundStyle(.secondary)
        }
    }
}
