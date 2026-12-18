import LibreChatProtocol
import SwiftUI

struct LangfuseSettingsView: View {
    let repository: LibreChatRepository
    let context: LangfuseContext
    let onUnauthorized: @MainActor () async -> Void

    @State private var status: LangfuseStatus?
    @State private var credentials = LangfuseCredentials()
    @State private var busy = false
    @State private var notice: String?
    @State private var failure: String?
    @State private var result: LangfuseSyncResult?
    @State private var confirmingSync = false
    @State private var confirmingSave = false
    @Environment(\.scenePhase) private var phase

    private enum Action {
        case load, test, save(Bool), setSync(Bool), sync
    }

    var body: some View {
        Form {
            if busy { ProgressView("Contacting LibreChat") }
            if let failure {
                Section {
                    Label(failure, systemImage: "exclamationmark.triangle")
                    Button("Reload settings") { Task { await run(.load) } }
                }
            }
            if let notice { Text(notice).foregroundStyle(.secondary) }
            if let status {
                if context.access.connection && status.connectionAvailable != false {
                    connection(status)
                }
                if context.access.prompts && status.promptSync.available {
                    prompts(status)
                }
            }
        }
        .disabled(busy)
        .navigationTitle("Langfuse")
        .navigationBarTitleDisplayMode(.inline)
        .task { if status == nil { await run(.load) } }
        .onChange(of: phase) { _, phase in
            if phase == .background { resetCredentials() }
        }
        .onDisappear { resetCredentials() }
        .confirmationDialog("Sync Langfuse prompts?", isPresented: $confirmingSync, titleVisibility: .visible) {
            Button("Sync now") { Task { await run(.sync) } }
        } message: {
            Text("Adds links for new text prompts to the LibreChat library. Existing prompts and sharing permissions stay unchanged.")
        }
        .confirmationDialog("Save Langfuse connection?", isPresented: $confirmingSave, titleVisibility: .visible) {
            Button("Save connection") {
                if let status { Task { await run(.save(!status.configured || status.enabled)) } }
            }
        } message: {
            Text("An enabled connection can send traces from this deployment to the selected Langfuse project.")
        }
    }

    private func connection(_ status: LangfuseStatus) -> some View {
        let changed = credentials.changed(from: status)
        let valid = credentials.canTest(status)
        return Section {
            if status.configured {
                Toggle("Tracing", isOn: Binding(
                    get: { status.enabled },
                    set: { enabled in Task { await run(.save(enabled)) } }
                ))
                .disabled(changed || (!status.enabled && !valid))
            }
            Picker("Destination", selection: $credentials.destination) {
                if !status.hasDestination(status.initialDestination) {
                    Text("Unavailable").tag(status.initialDestination)
                }
                ForEach(status.destinations, id: \.key) { destination in
                    Text(destination.key).tag(destination.key)
                }
            }
            if let destination = status.destinations.first(where: { $0.key == credentials.destination }) {
                Text(destination.baseUrl)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
            Group {
                SecureField(status.configured ? "Replace public key" : "Public key", text: $credentials.publicKey)
                SecureField(status.configured ? "Replace secret key" : "Secret key", text: $credentials.secretKey)
            }
            .autocorrectionDisabled()
            .textInputAutocapitalization(.never)
            .privacySensitive()
            Button("Test connection") { Task { await run(.test) } }.disabled(!valid)
            Button(status.configured ? "Save changes" : "Save and enable tracing") { confirmingSave = true }
                .disabled(!valid || !changed)
            if changed { Button("Discard changes") { resetCredentials() } }
        } header: {
            Text("Connection")
        } footer: {
            Text("Tracing may send conversation data to Langfuse. Leave both fields blank to keep saved credentials. Enter both keys for a new destination. Changing the public key also requires the secret.")
        }
        .onChange(of: credentials.destination) { _, _ in
            credentials.publicKey = ""
            credentials.secretKey = ""
            notice = nil
        }
        .onChange(of: credentials.publicKey) { _, _ in if !busy && changed { notice = nil } }
        .onChange(of: credentials.secretKey) { _, _ in if !busy && changed { notice = nil } }
    }

    private func prompts(_ status: LangfuseStatus) -> some View {
        Section("Prompt sync") {
            Toggle("Enable prompt sync", isOn: Binding(
                get: { status.promptSync.enabled },
                set: { enabled in Task { await run(.setSync(enabled)) } }
            ))
            if status.promptSync.enabled {
                NavigationLink("Browse Langfuse prompts") {
                    LangfuseCatalog(repository: repository, context: context, onUnauthorized: onUnauthorized)
                }
                if context.access.canSync {
                    Button("Sync now") { confirmingSync = true }
                }
                if let result {
                    Text("Created \(result.created), unchanged \(result.unchanged), skipped \(result.skipped).")
                    if result.complete == false {
                        Label("Partial sync. Raise the server’s prompt page limit to import the rest.", systemImage: "exclamationmark.triangle")
                    }
                }
            }
        }
        .disabled(credentials.changed(from: status))
    }

    private func resetCredentials() {
        credentials = LangfuseCredentials(destination: status?.initialDestination ?? "")
    }

    private func run(_ action: Action) async {
        #if DEBUG
        if let audit = ParityAudit.current {
            busy = audit.loading
            if audit.failed { failure = audit.failure }
            else if !audit.loading {
                status = audit.status
                credentials = LangfuseCredentials(destination: audit.status.initialDestination)
            }
            return
        }
        #endif
        guard !busy else { return }
        busy = true
        defer { busy = false }
        failure = nil
        notice = nil
        result = nil
        let draft = credentials
        do {
            switch action {
            case .load:
                status = nil
                resetCredentials()
                status = try await repository.langfuse(LangfuseAPI.status(), in: context)
            case .test:
                guard let status, context.access.connection else { return }
                let response = try await repository.langfuse(draft.test(status), in: context)
                if response.success {
                    notice = "Connection verified."
                } else {
                    failure = response.errorCode == "invalid_credentials"
                        ? "Langfuse rejected these credentials." : "Couldn’t verify this connection."
                }
                return
            case .save(let enabled):
                guard let current = status, context.access.connection else { return }
                let request = try draft.save(current, enabled: enabled)
                status = try await repository.langfuse(request, in: context)
                notice = "Connection saved."
            case .setSync(let enabled):
                guard context.access.prompts, status?.promptSync.available == true else { return }
                status = try await repository.langfuse(LangfuseAPI.setPromptSync(enabled), in: context)
            case .sync:
                guard context.access.canSync, status?.promptSync.enabled == true else { return }
                result = try await repository.langfuse(LangfuseAPI.sync(), in: context)
            }
            resetCredentials()
        } catch {
            if error.isUnauthorized { await onUnauthorized() }
            // Never echo server error text from credential operations. A lost
            // write response requires fresh settings before the next change.
            status = nil
            resetCredentials()
            failure = "Couldn’t confirm the Langfuse settings. Reload before trying again."
            if case .sync = action {
                failure = "Couldn’t confirm the import. Check the prompt library before starting another sync."
            }
        }
    }
}

struct LangfuseCatalog: View {
    let repository: LibreChatRepository
    let context: LangfuseContext
    let onUnauthorized: @MainActor () async -> Void
    @State private var page: LangfusePage?
    @State private var name = ""
    @State private var label = ""
    @State private var tag = ""
    @State private var loading = false
    @State private var failed = false

    var body: some View {
        List {
            Section("Filter prompts") {
                TextField("Name", text: $name)
                TextField("Label", text: $label)
                TextField("Tag", text: $tag)
                Button("Search") { Task { await load(1) } }
            }
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            if loading { ProgressView("Loading prompts") }
            if failed { Text("Couldn’t load the catalog. Check the connection and search again.") }
            if let page {
                Section("Prompts") {
                    if page.items.isEmpty { Text("No prompts found.") }
                    ForEach(page.items, id: \.name) { item in
                        NavigationLink {
                            LangfusePreview(repository: repository, context: context,
                                            item: item, onUnauthorized: onUnauthorized)
                        } label: {
                            VStack(alignment: .leading) {
                                Text(item.name)
                                Text(([item.type] + item.labels + item.tags).joined(separator: " · "))
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        .disabled(item.type != "text")
                    }
                }
                if page.meta.totalPages > 1 {
                    Section("Page \(page.meta.page) of \(page.meta.totalPages)") {
                        if page.meta.page > 1 {
                            Button("Previous page") { Task { await load(page.meta.page - 1) } }
                        }
                        if page.meta.page < page.meta.totalPages {
                            Button("Next page") { Task { await load(page.meta.page + 1) } }
                        }
                    }
                }
            }
        }
        .disabled(loading)
        .navigationTitle("Langfuse prompts")
        .navigationBarTitleDisplayMode(.inline)
        .task { if page == nil { await load(1) } }
        .onChange(of: [name, label, tag]) { _, _ in page = nil }
    }

    private func load(_ number: Int) async {
        #if DEBUG
        if let audit = ParityAudit.current {
            loading = audit.loading
            failed = audit.failed
            if !loading && !failed { page = audit.catalog }
            return
        }
        #endif
        guard !loading else { return }
        loading = true
        defer { loading = false }
        page = nil
        failed = false
        do {
            let request = LangfuseAPI.prompts(page: number, name: name, label: label, tag: tag)
            page = try await repository.langfuse(request, in: context)
        } catch {
            if error.isUnauthorized { await onUnauthorized() }
            failed = true
        }
    }
}

struct LangfusePreview: View {
    let repository: LibreChatRepository
    let context: LangfuseContext
    let item: LangfusePage.Item
    let onUnauthorized: @MainActor () async -> Void
    @State private var version = 0
    @State private var prompt: LangfusePrompt?
    @State private var failed = false

    var body: some View {
        List {
            Text(item.name).font(.headline)
            Picker("Revision", selection: $version) {
                Text("Production").tag(0)
                ForEach(item.versions.sorted(by: >), id: \.self) { value in
                    Text("Version \(value)").tag(value)
                }
            }
            if let prompt {
                Section("Version \(prompt.version)") {
                    Text(prompt.prompt).textSelection(.enabled)
                }
            } else if failed {
                Text("Couldn’t load this revision. Try another version.")
            } else {
                ProgressView("Loading revision")
            }
        }
        .navigationTitle("Prompt revision")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: version) {
            prompt = nil
            failed = false
            #if DEBUG
            if let audit = ParityAudit.current {
                failed = audit.failed
                if !audit.loading && !failed { prompt = audit.revision }
                return
            }
            #endif
            let requested = version
            do {
                let request = LangfuseAPI.prompt(item.name, version: requested == 0 ? nil : requested)
                let value = try await repository.langfuse(request, in: context)
                guard !Task.isCancelled, version == requested else { return }
                guard value.name == item.name, requested == 0 || value.version == requested else {
                    throw LibreChatProtocolError.invalidResponse
                }
                prompt = value
            } catch {
                guard !Task.isCancelled else { return }
                if error.isUnauthorized { await onUnauthorized() }
                failed = true
            }
        }
    }
}
