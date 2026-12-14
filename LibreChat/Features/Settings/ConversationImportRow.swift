import LibreChatProtocol
import SwiftUI
import UniformTypeIdentifiers

/// Imports conversations from a JSON export, like the web's Data controls
/// "Import conversations" row.
struct ConversationImportRow: View {
    let appModel: AppModel
    /// Reloads the sidebar list, since the server does not return the
    /// imported conversations.
    var onImported: (() async -> Void)?

    @State private var isPickingFile = false
    @State private var isImporting = false
    @State private var result: ImportResult?

    var body: some View {
        Button {
            isPickingFile = true
        } label: {
            HStack {
                Label("Import conversations", systemImage: "square.and.arrow.down")
                Spacer()
                if isImporting {
                    ProgressView()
                }
            }
        }
        .disabled(isImporting || appModel.isOffline)
        .accessibilityHint("Imports conversations from a JSON file.")
        .fileImporter(isPresented: $isPickingFile, allowedContentTypes: [.json]) { selection in
            guard case let .success(url) = selection else { return }
            Task { await importFile(at: url) }
        }
        .alert(item: $result) { result in
            Alert(title: Text(result.title), message: result.message.map(Text.init))
        }
    }

    private func importFile(at url: URL) async {
        guard let repository = appModel.repository else { return }
        isImporting = true
        defer { isImporting = false }
        let expire = appModel.expireSessionCallback()
        do {
            let data = try readFile(at: url)
            try await repository.importConversations(fileData: data, filename: url.lastPathComponent)
            result = ImportResult(title: "Conversations imported successfully", message: nil)
            await onImported?()
        } catch LibreChatProtocolError.unauthorized {
            await expire()
        } catch is CancellationError {
            return
        } catch {
            result = ImportResult(
                title: "There was an error importing your conversations",
                message: error.userFacingMessage
            )
        }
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
