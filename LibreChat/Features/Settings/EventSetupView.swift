import LibreChatProtocol
import SwiftUI
import UIKit

struct EventSetupView: View {
    let repository: LibreChatRepository
    let context: EventContext
    let onUnauthorized: @MainActor () async -> Void

    private struct Share: Identifiable {
        let id, name: String
    }
    @State private var share: Share?
    @State private var directory: EventDirectory?
    @State private var loading = true
    @State private var failed = false
    @State private var refresh = UUID()
    @State private var action: SetupAction?

    var body: some View {
        List {
            if loading {
                ProgressView("Loading connections")
            } else if let directory {
                if directory.access.read {
                    NavigationLink("Failed deliveries") { FailedDeliveries(parent: self, manage: directory.access.manage) }
                }
                sources(directory)
                connections(directory)
            } else if failed {
                ContentUnavailableView {
                    Label("Couldn’t load connections", systemImage: "exclamationmark.triangle")
                } description: {
                    Text("Check your connection and server access.")
                } actions: {
                    Button("Try again") { refresh = UUID() }
                }
            } else {
                ContentUnavailableView("No access to event connections", systemImage: "lock")
            }
        }
        .navigationTitle("Event connections")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            Button("Refresh", systemImage: "arrow.clockwise") { refresh = UUID() }
                .disabled(loading)
        }
        .task(id: refresh) {
            loading = true
            failed = false
            directory = nil
            defer { if !Task.isCancelled { loading = false } }
            do {
                let snapshot = try await repository.directory(context)
                try Task.checkCancellation()
                directory = snapshot
            } catch LibreChatProtocolError.unauthorized { await onUnauthorized() }
            catch { failed = true }
        }
        .sheet(item: $share, onDismiss: { refresh = UUID() }) { target in
            ResourceShareView(resourceType: .eventConnection, resourceID: target.id, resourceName: target.name,
                              repository: repository, onUnauthorized: onUnauthorized)
        }
        .sheet(item: $action, onDismiss: { refresh = UUID() }) { item in
            SetupConfirmation(repository: repository, context: context, action: item, onUnauthorized: onUnauthorized)
        }
    }

    @ViewBuilder private func sharing(_ access: EventSetup.Connection.Grant?, name: String, manager: Bool) -> some View {
        if let owner = access?.owner?.name { Text("Owner: \(owner)").font(.subheadline) }
        if let id = access?.sharingID(manager: manager) {
            Button("Share", systemImage: "person.badge.plus") { share = Share(id: id, name: name) }
                .buttonStyle(.borderless)
                .accessibilityLabel("Share \(name)")
        }
    }

    private func sources(_ snapshot: EventDirectory) -> some View {
        Section("Webhook sources") {
            if snapshot.sources.sources.isEmpty { Text("No sources").foregroundStyle(.secondary) }
            ForEach(snapshot.sources.sources) { source in
                VStack(alignment: .leading, spacing: 6) {
                    Text(source.name).font(.headline)
                    Text(source.status.capitalized).foregroundStyle(.secondary)
                    sharing(source.access, name: source.name, manager: snapshot.access.manage)
                    if source.rotating { Text("Two signing secrets active").font(.caption) }
                    Text(source.url).font(.footnote.monospaced()).textSelection(.enabled)
                    if snapshot.access.manage {
                        Menu("Manage source", systemImage: "ellipsis.circle") {
                            if source.rotating {
                                Button("Retire old secret", role: .destructive) {
                                    action = SetupAction("Retire old secret", source.name, .retire(source),
                                        detail: "Only the new secret will verify deliveries.", destructive: true)
                                }
                            } else {
                                Button("Rotate secret") {
                                    action = SetupAction("Rotate secret", source.name, .rotate(source),
                                        detail: "Switch your sender to the new secret before retiring the old one.")
                                }
                            }
                            Button("Remove source", role: .destructive) {
                                action = SetupAction("Remove source", source.name, .delete(source),
                                    detail: "This permanently stops deliveries to this URL.",
                                    destructive: true, usage: source.id)
                            }
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("Manage \(source.name)")
                    }
                }
                .padding(.vertical, 4)
            }
            if snapshot.access.manage && snapshot.sources.configured {
                if snapshot.sources.room {
                    Button("Add source", systemImage: "plus") {
                        action = SetupAction("Add source", "", .create(""),
                            detail: "Use a short name to identify the sender.")
                    }
                } else {
                    Text("The server’s source limit has been reached.").foregroundStyle(.secondary)
                }
            }
        }
    }

    private func connections(_ snapshot: EventDirectory) -> some View {
        let items = snapshot.connections.connections.filter { ["github", "linear"].contains($0.provider) }
        return Section {
            if items.isEmpty { Text("No connected accounts").foregroundStyle(.secondary) }
            ForEach(items) { item in
                let name = item.name ?? item.account.name
                VStack(alignment: .leading, spacing: 6) {
                    Text(name).font(.headline)
                    Text(item.provider == "linear" ? "Linear" : item.token ? "GitHub token" : "GitHub App")
                    Text(item.status.capitalized).foregroundStyle(.secondary)
                    sharing(item.access, name: name, manager: snapshot.access.manage)
                    if snapshot.access.manage || item.canDisconnect {
                        Menu("Manage connection", systemImage: "ellipsis.circle") {
                            if snapshot.access.manage {
                                Button(item.held ? "Resume" : "Suspend") {
                                    action = SetupAction(item.held ? "Resume" : "Suspend", name, .mark(item),
                                        detail: item.held ? "The provider may still suspend deliveries."
                                            : "This pauses deliveries for everyone using this connection.",
                                        destructive: !item.held, usage: item.held ? nil : item.id)
                                }
                            }
                            Button("Disconnect", role: .destructive) {
                                action = SetupAction("Disconnect", name, .disconnect(item),
                                    detail: "This removes the connection for everyone using it.",
                                    destructive: true, usage: item.id)
                            }
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("Manage \(name)")
                    }
                }
                .padding(.vertical, 4)
            }
            if snapshot.connections.tokens == true {
                Button("Connect GitHub", systemImage: "plus") {
                    action = SetupAction("Connect GitHub", "", .connect(""),
                        detail: "Your LibreChat server will store the token to receive events.")
                }
            }
        } header: {
            Text("Accounts")
        } footer: {
            if snapshot.access.manage {
                Text("Install the GitHub App or authorize Linear in LibreChat on the web.")
            }
        }
    }
}

private struct SetupAction: Identifiable {
    let id = UUID()
    let title, name, detail: String
    let change: EventChange
    let destructive: Bool
    let usage: String?

    init(_ title: String, _ name: String, _ change: EventChange, detail: String,
         destructive: Bool = false, usage: String? = nil) {
        self.title = title
        self.name = name
        self.change = change
        self.detail = detail
        self.destructive = destructive
        self.usage = usage
    }
}

private struct SetupConfirmation: View {
    let repository: LibreChatRepository
    let context: EventContext
    let action: SetupAction
    let onUnauthorized: @MainActor () async -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var value = ""
    @State private var saving = false
    @State private var failed = false
    @State private var usage: EventSetup.Usage?
    @State private var usageFailed = false
    @State private var issued: EventSetup.Issued?
    @State private var copied = false

    private var change: EventChange? {
        let input = value.trimmingCharacters(in: .whitespacesAndNewlines)
        switch action.change {
        case .connect: return (1...512).contains(input.utf16.count) ? .connect(input) : nil
        case .create: return (1...64).contains(input.utf16.count) ? .create(input) : nil
        default: return action.change
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                if let issued {
                    Section {
                        Text(issued.source.name).font(.headline)
                        Text(issued.source.url).font(.footnote.monospaced()).textSelection(.enabled)
                        Button(copied ? "Copy secret again" : "Copy signing secret") {
                            UIPasteboard.general.setItems([["public.utf8-plain-text": issued.secret]],
                                options: [.localOnly: true, .expirationDate: Date().addingTimeInterval(60)])
                            copied = true
                        }
                    } footer: {
                        Text("Copy now. The secret appears once and stays on this device’s clipboard for one minute.")
                    }
                } else if failed {
                    Text("Couldn’t confirm the change. Close to reload the latest state before trying again.")
                } else {
                    Section {
                        if !action.name.isEmpty { Text(action.name).font(.headline) }
                        Text(action.detail)
                        switch action.change {
                        case .create: TextField("Source name (up to 64 characters)", text: $value)
                        case .connect:
                            SecureField("GitHub access token", text: $value)
                                .textInputAutocapitalization(.never).autocorrectionDisabled()
                        default: EmptyView()
                        }
                    }
                    if let id = action.usage {
                        Section("Affected activity") {
                            if let usage {
                                LabeledContent("Subscriptions", value: String(usage.subscriptions))
                                LabeledContent("Watches", value: String(usage.watches))
                            } else if usageFailed {
                                Text("Usage unavailable. Other people may depend on this connection.")
                            } else {
                                ProgressView("Checking usage")
                            }
                        }
                        .task {
                            do { usage = try await repository.setupRead(EventSetup.usage(id), context) }
                            catch LibreChatProtocolError.unauthorized { await onUnauthorized() }
                            catch { usageFailed = true }
                        }
                    }
                    Button(action.title, role: action.destructive ? .destructive : nil) { saving = true }
                        .disabled(change == nil || (action.usage != nil && usage == nil && !usageFailed))
                    if saving { ProgressView("Saving") }
                }
            }
            .disabled(saving)
            .navigationTitle(issued == nil ? action.title : "Signing secret")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                Button(issued == nil && !failed ? "Cancel" : "Done") { dismiss() }
                    .disabled(saving)
            }
        }
        .interactiveDismissDisabled(saving || issued != nil)
        .task(id: saving) {
            guard saving, let change else { return }
            defer { saving = false }
            value = ""
            do {
                issued = try await repository.applyEventChange(change, in: context)
                if issued == nil { dismiss() }
            } catch LibreChatProtocolError.unauthorized { await onUnauthorized() }
            catch { failed = true }
        }
    }
}
