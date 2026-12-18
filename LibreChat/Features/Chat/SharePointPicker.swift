import LibreChatDomain
import LibreChatProtocol
import SwiftUI
import UniformTypeIdentifiers

struct SharePointPicker: View {
    let context: SharePointContext
    let repository: LibreChatRepository
    let receive: @MainActor (Data, String, String?) async throws -> Void
    @State private var importing = false

    init(context: SharePointContext, repository: LibreChatRepository, model: ChatModel) {
        self.context = context
        self.repository = repository
        let chat = model.conversation.id
        let target = model.conversation.target
        receive = { data, name, mime in
            guard model.profileID == context.profileID, model.accountID == context.accountID,
                  model.conversation.id == chat, model.conversation.target == target else {
                throw SharePointFailure.accessDenied
            }
            guard await model.attach(data: data, filename: name, mimeType: mime) else {
                throw LibreChatProtocolError.unsupported(
                    model.transientNotice ?? model.errorMessage ?? "Check the file and try again."
                )
            }
        }
    }

    init(context: SharePointContext, repository: LibreChatRepository,
         receive: @escaping @MainActor (Data, String, String?) async throws -> Void) {
        self.context = context
        self.repository = repository
        self.receive = receive
    }

    @Environment(\.dismiss) private var dismiss
    @State private var address = ""
    @State private var enteredAddress = ""
    @State private var showingAddress = false
    @State private var selection: [SharePointItem] = []
    @State private var progress: String?
    @State private var error: String?
    @State private var transfer: Task<Void, Never>?

    var body: some View {
        NavigationStack {
            folder(nil)
                .navigationDestination(for: SharePointDirectory.self) { directory in
                    panel(SharePointDirectoryView(context: context, repository: repository, directory: directory),
                          title: directory == .organization ? "Organization" : "Shared", root: false)
                }
                .navigationDestination(for: SharePointLocation.self) { location in
                    folder(nil, location: location)
                }
                .navigationDestination(for: SharePointChild.self) { child in
                    folder(child.item, location: child.location)
                }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.data], allowsMultipleSelection: true) { result in
            switch result {
            case .success(let urls):
                transfer = Task {
                    defer { transfer = nil; progress = nil }
                    for (index, url) in urls.enumerated() {
                        progress = "Importing \(index + 1) of \(urls.count)"
                        do {
                            let file = try await ImportedDocument.read(url, limit: ChatView.maximumImportedFileBytes)
                            try Task.checkCancellation()
                            try await receive(file.data, file.name, file.mime)
                        } catch {
                            if !Task.isCancelled { self.error = error.userFacingMessage }
                            return
                        }
                    }
                    if selection.isEmpty { dismiss() }
                }
            case .failure(let failure): error = failure.userFacingMessage
            }
        }
        .alert("Open SharePoint or OneDrive", isPresented: $showingAddress) {
            TextField("Site URL", text: $enteredAddress)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .keyboardType(.URL)
            Button("Open") {
                let proposed = enteredAddress.trimmingCharacters(in: .whitespacesAndNewlines)
                if let site = try? context.site.siteURL(proposed) {
                    address = proposed.isEmpty ? "" : site.absoluteString
                } else {
                    error = "Use a site or OneDrive for Business URL from this tenant."
                }
                enteredAddress = ""
            }
            Button("Cancel", role: .cancel) { enteredAddress = "" }
        } message: {
            Text("Paste a site or personal OneDrive URL for \(context.site.base.host ?? "SharePoint"). Leave blank for the default site.")
        }
        .interactiveDismissDisabled(transfer != nil)
        .onDisappear { transfer?.cancel() }
        .alert("SharePoint", isPresented: Binding(
            get: { error != nil }, set: { if !$0 { error = nil } }
        )) {
            Button("OK") { error = nil }
        } message: { Text(error ?? "") }
    }

    private func folder(_ item: SharePointItem?, location: SharePointLocation? = nil) -> some View {
        let view = SharePointFolder(
            context: context, repository: repository, parent: item, address: location == nil ? address : "",
            location: location, selection: $selection, openSite: { showingAddress = true }, openFiles: { importing = true }
        )
        return panel(view.id(address), title: item?.name ?? location?.name ?? "SharePoint",
                     root: item == nil && location == nil)
    }

    private func panel(_ content: some View, title: String, root: Bool) -> some View {
        content
            .disabled(transfer != nil)
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    if transfer != nil {
                        Button("Stop") { transfer?.cancel() }
                    } else if root {
                        Button("Cancel") { dismiss() }
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    if !selection.isEmpty {
                        Button("Attach (\(selection.count))") {
                            transfer = Task { await attachSelection() }
                        }
                        .disabled(transfer != nil)
                    }
                }
            }
            .safeAreaInset(edge: .bottom) {
                if let progress {
                    ProgressView(progress)
                        .padding()
                        .frame(maxWidth: .infinity)
                        .background(.regularMaterial)
                }
            }
    }

    private func attachSelection() async {
        defer { transfer = nil; progress = nil }
        let files = selection
        for (index, file) in files.enumerated() {
            progress = "Downloading \(index + 1) of \(files.count)"
            do {
                let data = try await repository.sharePointData(
                    context, file: file, limit: ChatView.maximumImportedFileBytes
                )
                try Task.checkCancellation()
                try await receive(data, file.name, file.mimeType)
                selection.removeAll { $0.id == file.id }
            } catch {
                guard !Task.isCancelled else { return }
                self.error = error is SharePointFailure ? "Couldn’t access \(file.name). Check your permissions." : error.userFacingMessage
                return
            }
        }
        dismiss()
    }
}

private struct SharePointFolder: View {
    let context: SharePointContext
    let repository: LibreChatRepository
    let parent: SharePointItem?
    let address: String
    let location: SharePointLocation?
    @Binding var selection: [SharePointItem]
    let openSite: () -> Void
    let openFiles: () -> Void
    @State private var entries: [SharePointItem] = []
    @State private var next: String?
    @State private var loading = false
    @State private var failure: String?
    @State private var query = ""
    @State private var loaded = false

    var body: some View {
        List {
            if parent == nil && location == nil {
                Section {
                    NavigationLink(value: SharePointDirectory.libraries) {
                        Label("Shared", systemImage: "person.2")
                    }
                    NavigationLink(value: SharePointDirectory.organization) {
                        Label("Organization", systemImage: "building.2")
                    }
                }
                Section {
                    Button("Open site or OneDrive by URL", systemImage: "link", action: openSite)
                    Button("OneDrive in Files", systemImage: "folder", action: openFiles)
                } footer: {
                    Text("In Files, choose Browse, then OneDrive under Locations. Sign in to the OneDrive app first.")
                }
                Section {
                    if let url = try? context.site.siteURL(address) {
                        Text(url.absoluteString).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            ForEach(entries.filter { query.isEmpty || $0.name.localizedCaseInsensitiveContains(query) }) { entry in
                if entry.kind == .file {
                    fileRow(entry)
                } else {
                    NavigationLink(value: SharePointChild(item: entry, location: location)) {
                        Label(entry.name, systemImage: entry.kind == .library ? "books.vertical" : "folder")
                    }
                }
            }
            if loading {
                ProgressView("Loading files")
            } else if let failure {
                Text(failure).foregroundStyle(.secondary)
                Button("Try again") { Task { await load() } }
            } else if next != nil {
                Button("Load more") { Task { await load() } }
            } else if loaded && entries.isEmpty {
                ContentUnavailableView("No items", systemImage: "folder")
            }
        }
        .searchable(text: $query, prompt: "Filter loaded items")
        .task { if !loaded { await load() } }
    }

    private func fileRow(_ file: SharePointItem) -> some View {
        let selected = selection.contains { $0.id == file.id }
        let tooLarge = (file.size ?? 0) > ChatView.maximumImportedFileBytes
        return Button {
            if selected { selection.removeAll { $0.id == file.id } }
            else { selection.append(file) }
        } label: {
            HStack {
                VStack(alignment: .leading) {
                    Text(file.name)
                    if tooLarge {
                        Text("Too large to attach").font(.caption).foregroundStyle(.secondary)
                    } else if let size = file.size {
                        Text(ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                Spacer()
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(selected ? Color.accentColor : Color.secondary)
                    .accessibilityHidden(true)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(tooLarge)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func load() async {
        guard !loading else { return }
        #if DEBUG
        if let audit = ParityAudit.current {
            loading = audit.loading
            loaded = !loading
            if audit.failed { failure = "Couldn’t open this library. Check your connection and SharePoint permissions." }
            else if !loading && !audit.empty { entries = audit.libraries }
            return
        }
        #endif
        loading = true
        failure = nil
        defer { loading = false }
        do {
            let page = try await repository.sharePointPage(context, parent: parent, next: next, siteAddress: address, location: location)
            try Task.checkCancellation()
            var seen = Set(entries.map(\.id))
            entries += page.items.filter { seen.insert($0.id).inserted }
            next = page.next == next ? nil : page.next
            loaded = true
        } catch {
            if !Task.isCancelled {
                failure = "Couldn’t open this library. Check your connection and SharePoint permissions."
            }
        }
    }
}

struct ImportedDocument: Sendable {
    let name: String
    let mime: String?
    let data: Data

    static func read(_ url: URL, limit: Int) async throws -> Self {
        try await Task.detached(priority: .userInitiated) {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            let values = try url.resourceValues(forKeys: [.nameKey, .contentTypeKey])
            let copy = try ChatView.boundedStagedCopy(of: url, limit: limit)
            defer { try? FileManager.default.removeItem(at: copy) }
            return Self(name: values.name ?? url.lastPathComponent,
                        mime: values.contentType?.preferredMIMEType,
                        data: try Data(contentsOf: copy, options: .mappedIfSafe))
        }.value
    }
}

private struct SharePointChild: Hashable {
    let item: SharePointItem
    let location: SharePointLocation?
}

struct SharePointDirectoryView: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    let context: SharePointContext
    let repository: LibreChatRepository
    let directory: SharePointDirectory
    @State var sharedScope = SharePointDirectory.libraries
    @State private var text = ""
    @State private var submitted = ""

    var body: some View {
        let scope = directory == .organization ? directory : sharedScope
        List {
            if directory != .organization {
                Section {
                    let picker = Picker("Shared", selection: $sharedScope) {
                        Text("Libraries").tag(SharePointDirectory.libraries)
                        Text("OneDrive files").tag(SharePointDirectory.files)
                    }
                    if typeSize.isAccessibilitySize {
                        picker.pickerStyle(.inline)
                    } else {
                        picker.pickerStyle(.segmented)
                    }
                } footer: {
                    Text("Search shows indexed content you can access, which may include your own files.")
                }
            }
            SharePointResults(context: context, repository: repository, scope: scope, text: submitted)
                .id(Search(scope: scope, text: submitted, epoch: context.epoch))
        }
        .searchable(text: $text, prompt: "Search titles")
        .onSubmit(of: .search) { submitted = text.trimmingCharacters(in: .whitespacesAndNewlines) }
        .onChange(of: text) { _, value in
            if value.isEmpty { submitted = "" }
        }
    }

    private struct Search: Hashable {
        let scope: SharePointDirectory
        let text: String
        let epoch: UInt64
    }
}

private struct SharePointResults: View {
    let context: SharePointContext
    let repository: LibreChatRepository
    let scope: SharePointDirectory
    let text: String
    @State private var results: [SharePointLocation] = []
    @State private var start: Int? = 0
    @State private var loading = false
    @State private var failed = false

    var body: some View {
        Section {
            ForEach(results) { result in
                NavigationLink(value: result) {
                    VStack(alignment: .leading) {
                        Text(result.name)
                        Text(result.path).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            if loading {
                ProgressView("Searching SharePoint")
            } else if failed {
                Text("Couldn’t search SharePoint. Check your connection and permissions.")
                Button("Try again") { Task { await load() } }
            } else if start != nil {
                Button("Load more") { Task { await load() } }
            } else if results.isEmpty {
                ContentUnavailableView("No results", systemImage: "magnifyingglass")
            }
        }
        .task { if start == 0 && !failed { await load() } }
    }

    private func load() async {
        guard let offset = start, !loading else { return }
        #if DEBUG
        if let audit = ParityAudit.current {
            loading = audit.loading
            failed = audit.failed
            start = nil
            if !loading && !failed && !audit.empty { results = audit.locations(scope, site: context.site) }
            return
        }
        #endif
        loading = true
        failed = false
        defer { loading = false }
        do {
            let page = try await repository.sharePointDirectory(context, directory: scope, text: text, start: offset)
            try Task.checkCancellation()
            var seen = Set(results.map(\.id))
            results += page.locations.filter { seen.insert($0.id).inserted }
            start = page.next
        } catch {
            if !Task.isCancelled { failed = true }
        }
    }
}
