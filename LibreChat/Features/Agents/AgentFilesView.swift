import LibreChatDomain
import LibreChatProtocol
import SwiftUI
import UniformTypeIdentifiers

struct AgentFilesView: View {
    let agentID: AgentID
    let name: String
    let repository: LibreChatRepository
    let onUnauthorized: @MainActor () async -> Void
    let onChange: (AgentToolSelection?) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @State private var snapshot: AgentFileSnapshot?
    @State private var context: SharePointContext?
    @State private var cloudPurpose: AgentFilePurpose?
    @State private var localPurpose: AgentFilePurpose = .context
    @State private var importing = false
    @State private var removing: (file: LibreChatFileDTO, purpose: AgentFilePurpose)?
    @State private var busy = false
    @State private var error: String?
    @State private var changed = false

    var body: some View {
        NavigationStack {
            List {
                if let error {
                    Section {
                        Label(error, systemImage: "exclamationmark.triangle")
                        Button("Refresh files") { Task { await load() } }
                    }
                }
                if let list = snapshot?.list {
                    Section {
                        Text("File changes apply to \(name) immediately. People who use this agent may see information from these files.")
                        Text("Save Tools to apply any new capability choices.")
                    }
                    ForEach(AgentFilePurpose.allCases) { purpose in
                        fileSection(purpose, list: list)
                    }
                    if list.enabled.isEmpty && list.files.isEmpty {
                        Text("No file resources are available for this agent.")
                    }
                }
            }
            .disabled(busy)
            .overlay { if busy { ProgressView("Updating files").padding().background(.regularMaterial, in: .rect(cornerRadius: 16)) } }
            .navigationTitle("Agent files")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }.disabled(busy)
                }
            }
        }
        .interactiveDismissDisabled(busy)
        .task { await load() }
        .task(id: phase) {
            guard phase == .active else { return }
            let refreshed = await repository.sharePointContext()
            if !Task.isCancelled { context = refreshed }
        }
        .confirmationDialog("Remove file?", isPresented: Binding(
            get: { removing != nil }, set: { if !$0 { removing = nil } }
        ), titleVisibility: .visible, presenting: removing) { target in
            Button("Remove file", role: .destructive) {
                Task { await remove(target.file, from: target.purpose) }
            }
        } message: { target in
            Text("Remove \(target.file.filename ?? "this file") from \(target.purpose.title)? LibreChat may also delete the stored file if it is no longer shared.")
        }
        .sheet(item: $cloudPurpose) { purpose in
            if let context {
                SharePointPicker(context: context, repository: repository) { data, name, mime in
                    try await upload(ImportedDocument(name: name, mime: mime, data: data), to: purpose)
                }
            }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.data], allowsMultipleSelection: true) { result in
            Task {
                guard !busy else { return }
                busy = true
                defer { busy = false }
                do {
                    for url in try result.get() {
                        let document = try await ImportedDocument.read(url, limit: ChatView.maximumImportedFileBytes)
                        try await upload(document, to: localPurpose)
                    }
                } catch {
                    self.error = error.userFacingMessage
                }
            }
        }
    }

    @ViewBuilder private func fileSection(_ purpose: AgentFilePurpose, list: AgentFileList) -> some View {
        let files = list.files[purpose] ?? []
        if list.enabled.contains(purpose) || !files.isEmpty {
            Section {
                ForEach(files, id: \.fileID) { file in
                    HStack {
                        Text(file.filename ?? "File")
                        Spacer()
                        Button("Remove", systemImage: "minus.circle", role: .destructive) {
                            removing = (file, purpose)
                        }
                        .buttonStyle(.borderless)
                        .labelStyle(.iconOnly)
                        .accessibilityLabel("Remove \(file.filename ?? "file")")
                    }
                }
                if list.enabled.contains(purpose) {
                    Menu {
                        Button("Files and OneDrive", systemImage: "folder") {
                            localPurpose = purpose
                            importing = true
                        }
                        if context != nil {
                            Button("SharePoint and OneDrive", systemImage: "cloud") { cloudPurpose = purpose }
                        }
                    } label: {
                        Label("Add files", systemImage: "plus")
                    }
                    .accessibilityLabel("Add files to \(purpose.title)")
                }
            } header: {
                Text(purpose.title)
            } footer: {
                Text(purpose.detail)
            }
        }
    }

    private func load() async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        do {
            try await refresh()
            error = nil
        } catch {
            if error.isUnauthorized { await onUnauthorized() }
            self.error = error.userFacingMessage
        }
    }

    private func refresh() async throws {
        snapshot = nil
        let latest = try await repository.agentFiles(agentID)
        snapshot = latest
        if changed { onChange(latest.list.tools) }
    }

    private func upload(_ document: ImportedDocument, to purpose: AgentFilePurpose) async throws {
        guard let current = snapshot else { throw AgentManagementError.unavailable }
        changed = true
        onChange(nil)
        do {
            let id = try await repository.addAgentFile(document, to: current, purpose: purpose)
            try await refresh()
            guard snapshot?.list.files[purpose]?.contains(where: { $0.fileID == id }) == true else {
                throw LibreChatProtocolError.unsupported("Couldn’t confirm the file in \(purpose.title). Check the list before trying again.")
            }
            error = nil
        } catch {
            await reconcile(error)
            throw error
        }
    }

    private func remove(_ file: LibreChatFileDTO, from purpose: AgentFilePurpose) async {
        guard !busy, let current = snapshot else { return }
        busy = true
        defer { busy = false }
        changed = true
        onChange(nil)
        do {
            try await repository.removeAgentFile(file, from: current, purpose: purpose)
            try await refresh()
            guard snapshot?.list.files[purpose]?.contains(where: { $0.fileID == file.fileID }) != true else {
                throw LibreChatProtocolError.unsupported("The file is still attached.")
            }
            error = nil
        } catch {
            await reconcile(error)
        }
    }

    private func reconcile(_ failure: Error) async {
        error = failure.userFacingMessage
        if failure.isUnauthorized {
            snapshot = nil
            await onUnauthorized()
        } else {
            do {
                try await refresh()
            } catch {
                if error.isUnauthorized { await onUnauthorized() }
                self.error = "Couldn’t confirm the file changes. Refresh before trying again."
            }
        }
    }
}

private extension AgentFilePurpose {
    var title: String {
        switch self {
        case .context: "Context"
        case .search: "File search"
        case .code: "Code execution"
        }
    }

    var detail: String {
        switch self {
        case .context: "Include the text of these files in the agent’s context."
        case .search: "Let the agent search these files for relevant passages."
        case .code: "Make these files available to code run by the agent."
        }
    }
}
