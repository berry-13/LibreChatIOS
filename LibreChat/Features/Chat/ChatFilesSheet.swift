import LibreChatDomain
import LibreChatProtocol
import SwiftUI

/// The files a chat carried when its menu opened.
struct ChatFilesSelection: Identifiable {
    let id = UUID()
    let rows: [ChatFileRow]
}

/// A chat's files and whether each is still sent with new messages, as in
/// the web's Session panel. A file left out stays on the message that
/// carried it; it is only no longer sent to the model or handed to its tools.
struct ChatFilesSheet: View {
    let conversationID: ConversationID
    let rows: [ChatFileRow]
    let repository: LibreChatRepository
    let onUnauthorized: @MainActor () async -> Void

    @Environment(\.dismiss) private var dismiss
    /// Nil until the stored list is read: a switch shown before then would be
    /// a guess, and moving it could send the opposite of what was meant.
    @State private var excluded: Set<String>?
    @State private var loadFailed = false
    @State private var changeError: String?
    /// The file whose change is in flight. Each answer replaces the whole
    /// list, so changes run one at a time: an older answer arriving last
    /// would otherwise undo a newer change on screen.
    @State private var saving: String?

    var body: some View {
        NavigationStack {
            List {
                if loadFailed {
                    Section {
                        Label(
                            "Could not check which files are left out, so they cannot be changed yet.",
                            systemImage: "exclamationmark.triangle.fill"
                        )
                        .foregroundStyle(.red)
                        Button("Retry") { Task { await load() } }
                    }
                }
                if let changeError {
                    Section {
                        Label(changeError, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red)
                    }
                }
                Section {
                    ForEach(rows) { row in
                        ChatFileToggleRow(
                            row: row,
                            isExcluded: excluded?.contains(row.id) == true,
                            isEnabled: excluded != nil && saving == nil
                        ) { include in
                            Task { await set(row, excluded: !include) }
                        }
                    }
                } footer: {
                    Text("Files you turn off stay in the chat but are no longer sent with new messages.")
                }
            }
            .navigationTitle("Files")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .task { await load() }
        }
    }

    private func load() async {
        loadFailed = false
        do {
            excluded = try await repository.excludedFileIDs(conversationID: conversationID)
        } catch is CancellationError {
            return
        } catch LibreChatProtocolError.unauthorized {
            await onUnauthorized()
        } catch {
            if excluded == nil { loadFailed = true }
        }
    }

    private func set(_ row: ChatFileRow, excluded next: Bool) async {
        guard excluded != nil, saving == nil else { return }
        saving = row.id
        defer { saving = nil }
        changeError = nil
        do {
            excluded = try await repository.setFileExcluded(row.id, excluded: next, conversationID: conversationID)
        } catch LibreChatProtocolError.unauthorized {
            await onUnauthorized()
        } catch LibreChatProtocolError.httpStatus(409, _, _) {
            changeError = "Too many files are left out of this chat. Include some before leaving out more."
        } catch {
            changeError = "That change was not saved. Try again."
        }
    }
}

private struct ChatFileToggleRow: View {
    let row: ChatFileRow
    let isExcluded: Bool
    let isEnabled: Bool
    let onChange: (Bool) -> Void

    var body: some View {
        Toggle(isOn: Binding(get: { !isExcluded }, set: onChange)) {
            Label {
                VStack(alignment: .leading, spacing: 2) {
                    Text(name)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .foregroundStyle(isExcluded ? .secondary : .primary)
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            } icon: {
                Image(systemName: row.isImage ? "photo" : "doc.text")
                    .foregroundStyle(isExcluded ? .tertiary : .secondary)
            }
        }
        .disabled(!isEnabled)
        .accessibilityLabel("Use \(name) in new messages")
    }

    /// A file a message only points at has no name of its own stored with it.
    private var name: String {
        row.name.isEmpty ? (row.isImage ? "Image" : "File") : row.name
    }

    /// What happens to the file, in the reader's words rather than the storage's.
    private var detail: String {
        var parts: [String] = []
        if isExcluded {
            parts.append("Left out")
        } else {
            if row.made { parts.append("Made in this chat") }
            switch row.delivery {
            case .file: parts.append("Sent to the model")
            case .text: parts.append("Read as text")
            case .viaTools: break
            }
            if row.search { parts.append("Searchable") }
            if row.code { parts.append("In the code environment") }
        }
        if let bytes = row.bytes {
            parts.append(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file))
        }
        return parts.joined(separator: " · ")
    }
}
