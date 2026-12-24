import LibreChatProtocol
import SwiftUI
import UniformTypeIdentifiers

/// Imports conversations from a JSON or ZIP export, like the web's Data
/// controls "Import conversations" row. The server checks the export, waits
/// for confirmation and keeps importing when this screen is closed.
struct ConversationImportRow: View {
    let appModel: AppModel
    /// Reloads the sidebar list, since the server does not return the
    /// imported conversations.
    var onImported: (() async -> Void)?

    @State private var isPickingFile = false
    @State private var isUploading = false
    @State private var isChanging = false
    @State private var job: ConversationImportJob?
    /// Bumped when an upload or action sets `job`, so a status read that
    /// started earlier cannot replace it.
    @State private var revision = 0
    @State private var watchedJobID: String?
    @State private var result: ImportResult?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Button {
                isPickingFile = true
            } label: {
                HStack {
                    Label("Import conversations", systemImage: "square.and.arrow.down")
                    Spacer()
                    if isUploading || job?.isRunning == true {
                        ProgressView()
                    }
                }
                .contentShape(Rectangle())
            }
            .disabled(isUploading || job?.isFinished == false || appModel.isOffline)
            .accessibilityHint("Imports conversations from a JSON or ZIP file.")

            if let job, !job.isFinished {
                Text(progressText(job))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                HStack(spacing: 24) {
                    if job.state == "ready" {
                        Button("Import") { Task { await change(job, "confirm") } }
                    }
                    if job.state != "cancelling" {
                        Button("Cancel", role: .cancel) { Task { await change(job, "cancel") } }
                    }
                }
                .disabled(isChanging || appModel.isOffline)
            }
        }
        .buttonStyle(.borderless)
        .fileImporter(isPresented: $isPickingFile, allowedContentTypes: [.json, .zip]) { selection in
            guard case let .success(url) = selection else { return }
            Task { await importFile(at: url) }
        }
        .alert(item: $result) { result in
            Alert(title: Text(result.title), message: result.message.map(Text.init))
        }
        .task { await refresh() }
        // A waiting preview is polled too: it can expire or be confirmed on the web.
        .task(id: job.map { "\($0.id) \($0.isRunning)" }) {
            guard let job, !job.isFinished else { return }
            let interval: Duration = job.isRunning ? .seconds(1) : .seconds(5)
            while !Task.isCancelled {
                try? await Task.sleep(for: interval)
                guard !Task.isCancelled else { return }
                await refresh()
            }
        }
    }

    private func progressText(_ job: ConversationImportJob) -> String {
        switch job.state {
        case "inspecting": "Checking export: \(job.total) found"
        case "ready": job.total == 1 ? "1 conversation found" : "\(job.total) conversations found"
        case "cancelling": "Finishing the current conversation"
        default: "Importing \(job.imported + job.skipped) of \(job.total)"
        }
    }

    private func importFile(at url: URL) async {
        guard let repository = appModel.repository else { return }
        isUploading = true
        defer { isUploading = false }
        let expire = appModel.expireSessionCallback()
        do {
            let data = try readFile(at: url)
            let filename = url.lastPathComponent
            if let started = try await repository.inspectConversationExport(fileData: data, filename: filename) {
                revision += 1
                job = started
                return
            }
            guard url.pathExtension.lowercased() != "zip" else {
                throw LibreChatProtocolError.unsupported("This server only imports JSON files.")
            }
            try await repository.importConversations(fileData: data, filename: filename)
            result = ImportResult(title: "Conversations imported successfully", message: nil)
            await onImported?()
        } catch LibreChatProtocolError.unauthorized {
            await expire()
        } catch is CancellationError {
            return
        } catch LibreChatProtocolError.httpStatus(409, _, _) {
            await refresh()
            if job == nil {
                fail("An import is already active. Try again shortly.")
            }
        } catch {
            fail(error.userFacingMessage)
        }
    }

    private func change(_ current: ConversationImportJob, _ action: String) async {
        guard let repository = appModel.repository else { return }
        isChanging = true
        defer { isChanging = false }
        let expire = appModel.expireSessionCallback()
        do {
            if let changed = try await repository.updateConversationImport(jobID: current.id, action: action) {
                revision += 1
                apply(changed)
            }
        } catch LibreChatProtocolError.unauthorized {
            await expire()
        } catch {
            // The server may have applied the action before the response was lost.
            await refresh()
            if job?.state == current.state {
                fail("Could not update the import. Try again.")
            }
        }
    }

    /// A failed read keeps what is on screen; the next poll tries again.
    private func refresh() async {
        guard let repository = appModel.repository else { return }
        let expire = appModel.expireSessionCallback()
        let seen = revision
        do {
            let latest = try await repository.conversationImportJob()
            guard seen == revision else { return }
            if let latest {
                apply(latest)
            } else {
                // Finished and dismissed on another device.
                let missed = job?.isFinished == false
                job = nil
                if missed {
                    Task { await onImported?() }
                }
            }
        } catch LibreChatProtocolError.unauthorized {
            await expire()
        } catch {
            return
        }
    }

    private func apply(_ latest: ConversationImportJob) {
        guard latest.isFinished else {
            job = latest
            if latest.state == "importing" {
                reloadWhenImported(latest.id)
            }
            return
        }
        // A slower read can report the same finished job again.
        guard job?.id != latest.id || job?.isFinished == false else { return }
        job = latest
        switch latest.state {
        case "completed":
            result = ImportResult(title: "\(latest.imported) imported, \(latest.skipped) skipped", message: nil)
        case "cancelled":
            result = ImportResult(title: "Import cancelled", message: "\(latest.imported) imported.")
        default:
            fail(latest.failureText)
        }
        // Unstructured: the polling task ends as soon as the job does.
        Task {
            _ = try? await appModel.repository?.updateConversationImport(jobID: latest.id, action: "dismiss")
            // A watched import reloads the list itself.
            if latest.imported > 0, watchedJobID != latest.id {
                await onImported?()
            }
        }
    }

    /// Unstructured on purpose: closing Settings ends this row's polling, and
    /// the chat list still has to show what was imported.
    private func reloadWhenImported(_ jobID: String) {
        guard watchedJobID != jobID,
              let repository = appModel.repository,
              let onImported else { return }
        watchedJobID = jobID
        let expire = appModel.expireSessionCallback()
        Task {
            var delay = 2
            while appModel.repository === repository {
                try? await Task.sleep(for: .seconds(delay))
                do {
                    let latest = try await repository.conversationImportJob()
                    delay = 2
                    guard let latest, latest.id == jobID, latest.isRunning else { break }
                } catch LibreChatProtocolError.unauthorized {
                    await expire()
                    return
                } catch {
                    // Keep watching: reloading during an outage would miss
                    // the rest of the import.
                    delay = min(delay * 2, 30)
                }
            }
            guard appModel.repository === repository else { return }
            await onImported()
        }
    }

    private func fail(_ message: String) {
        result = ImportResult(title: "There was an error importing your conversations", message: message)
    }

    private func readFile(at url: URL) throws -> Data {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        // Checked before reading: the export and its multipart copy both sit
        // in memory, so an oversized file must fail here, not end the app.
        let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        let limit = LibreChatConversationImportAPI.maximumFileBytes
        guard size <= limit else {
            throw LibreChatProtocolError.unsupported(
                "The file is too large. Please upload a file smaller than \(limit / (1024 * 1024)) MB."
            )
        }
        return try Data(contentsOf: url, options: .mappedIfSafe)
    }
}

private struct ImportResult: Identifiable {
    let id = UUID()
    let title: String
    let message: String?
}
