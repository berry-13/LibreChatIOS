import LibreChatDomain
import LibreChatProtocol
import SwiftUI

struct ChannelSettings: View {
    let client: ChannelClient
    let service: ChatProvider
    @State private var links: [PersonalLinks.Item] = []
    @State private var next: String?
    @State private var loading = true
    @State private var failed = false
    @State private var changed = false
    @State private var refresh = UUID()
    @State private var remove: PersonalLinks.Item?
    @State private var removeAll = false
    @State private var linking = false
    @State private var editor: ChannelAppSelection?
    @State private var managementRefresh = UUID()

    private var path: [String] { ["channels", "links", service.rawValue] }
    private var active: Int { links.filter { $0.state == "active" }.count }

    var body: some View {
        List {
            Section("Linked accounts") {
                ForEach(links) { item in
                    VStack(alignment: .leading, spacing: 5) {
                        let name = item.actorHandle ?? item.workspaceName ?? service.name
                        let details = [item.workspaceName, item.channelName, item.agentId].compactMap { $0 }.filter { $0 != name }
                        Text(name).font(.headline)
                        if !details.isEmpty { Text(details.joined(separator: " · ")) }
                        Text((item.reason ?? item.state).replacingOccurrences(of: "_", with: " ").capitalized)
                            .foregroundStyle(.secondary)
                        if item.state == "active" {
                            let expiry = Date(timeIntervalSince1970: item.expiresAtMs / 1000)
                            Text("Expires \(expiry.formatted())").font(.subheadline)
                        }
                        if item.state != "revoked" && item.state != "expired" {
                            Button("Unlink", role: .destructive) { remove = item }
                                .buttonStyle(.borderless)
                                .accessibilityLabel("Unlink \(name)")
                                .accessibilityHint(details.joined(separator: ", "))
                        }
                    }
                }
                if loading { ProgressView() }
                else if failed { Button("Couldn’t load accounts. Retry") { restart() } }
                else if let next { Button("Load more") { Task { await load(next) } } }
                else if links.isEmpty { Text("No linked accounts").foregroundStyle(.secondary) }
                if changed { Text("Couldn’t confirm the change. Check your accounts.") }
                Button("Link account", systemImage: "link") { linking = true }
                if active > 1 && next == nil && !failed {
                    Button("Unlink all", role: .destructive) { removeAll = true }
                }
            }
            .disabled(loading)
            ChannelManagement(client: client, service: service, editor: $editor).id(managementRefresh)
        }
        .navigationTitle(service.name)
        .toolbar { Button("Refresh", systemImage: "arrow.clockwise") { changed = false; restart() }.disabled(loading) }
        .task(id: refresh) { await load(nil) }
        .sheet(item: $editor, onDismiss: { managementRefresh = UUID() }) { item in
            NavigationStack {
                ChannelAppForm(client: client, service: service, app: item.app, setup: item.setup)
            }
        }
        .sheet(isPresented: $linking, onDismiss: restart) {
            ChannelLinkSheet(client: client, service: service)
        }
        .alert("Unlink this account?", isPresented: Binding(get: { remove != nil }, set: { if !$0 { remove = nil } }),
               presenting: remove) { item in
            Button("Unlink", role: .destructive) { Task { await unlink(item) } }
            Button("Cancel", role: .cancel) {}
        } message: { item in Text(item.actorHandle ?? item.workspaceName ?? service.name) }
        .alert("Unlink all \(active) active accounts?", isPresented: $removeAll) {
            Button("Unlink all", role: .destructive) { Task { await unlink(nil) } }
            Button("Cancel", role: .cancel) {}
        }
    }

    private func restart() {
        loading = true
        links = []
        next = nil
        refresh = UUID()
        managementRefresh = UUID()
    }

    private func load(_ cursor: String?) async {
        loading = true
        failed = false
        defer { if !Task.isCancelled { loading = false } }
        do {
            let page: PersonalLinks = try await client.read(path, cursor.map { ["cursor": $0] } ?? [:])
            guard page.provider == service.rawValue, cursor == nil || cursor != page.nextCursor else {
                throw LibreChatProtocolError.invalidResponse
            }
            var seen = Set(links.map(\.id))
            links += page.items.filter { seen.insert($0.id).inserted }
            next = page.nextCursor
        } catch LibreChatProtocolError.unauthorized { await client.onUnauthorized() }
        catch { if !Task.isCancelled { failed = true } }
    }

    private func unlink(_ item: PersonalLinks.Item?) async {
        guard !loading else { return }
        loading = true
        changed = false
        do {
            let result: JSONValue
            if let item {
                result = try await client.write(path + [item.id], .delete, ["revision": .string(item.revision)])
                guard result["linkId"]?.stringValue == item.id, result["state"]?.stringValue == "revoked" else {
                    throw LibreChatProtocolError.invalidResponse
                }
            } else {
                result = try await client.write(path, .delete, ["expectedActiveCount": .number(Double(active))])
                guard result["revokedCount"]?.intValue != nil else { throw LibreChatProtocolError.invalidResponse }
            }
            guard result["provider"]?.stringValue == service.rawValue else { throw LibreChatProtocolError.invalidResponse }
        } catch LibreChatProtocolError.unauthorized { await client.onUnauthorized() }
        catch { changed = true }
        restart()
    }
}

private struct ChannelLinkSheet: View {
    let client: ChannelClient
    let service: ChatProvider
    @Environment(\.dismiss) private var dismiss
    @State private var input = ""
    @State private var preview: ChannelConsent.Preview?
    @State private var busy = false
    @State private var failed = false

    private var ticket: String? { service.ticket(input, server: client.owner.server) }

    var body: some View {
        NavigationStack {
            Form {
                if failed {
                    Text("Request a new link in \(service.name).")
                    Button("Try another link") { input = ""; preview = nil; failed = false }
                } else if let preview {
                    Section {
                        LabeledContent("LibreChat", value: preview.accountLabel ?? client.accountName)
                        if let actor = preview.actorName ?? preview.actorHandle {
                            LabeledContent(service.name, value: actor)
                        }
                        if let workspace = preview.workspaceName { Text(workspace) }
                        if let channel = preview.channelName { Text(channel) }
                        if let scope = preview.scopeType { LabeledContent("Scope", value: scope.capitalized) }
                        if preview.emailMatches == false { Text("The account emails differ.").foregroundStyle(.orange) }
                        if preview.hasPendingPrompt == true { Text("Confirmation will send your waiting message.") }
                    }
                    if preview.state == "active" {
                        Text("Linked")
                    } else if preview.authMode == "oauth", let link = URL(string: input.trimmingCharacters(in: .whitespacesAndNewlines)) {
                        Link("Continue on the web", destination: link)
                    } else if preview.state == "accepted" {
                        if let pin = preview.pin, preview.nextStep == "modal_pin" {
                            TimelineView(.periodic(from: .now, by: 1)) { clock in
                                if clock.date >= preview.expires { Text("Code expired") } else {
                                    Text("Enter this code in Discord.")
                                    Text(pin).font(.title.monospaced()).privacySensitive()
                                }
                            }
                        } else {
                            Text("Confirm in \(service.name).")
                        }
                    } else {
                        TimelineView(.periodic(from: .now, by: 1)) { clock in
                            Button("Link account") { Task { await submit(preview) } }
                                .disabled(!preview.canAccept(service, now: clock.date))
                        }
                        Text("Only link your own account. It can use agents with your access.")
                    }
                } else {
                    Text(service == .discord ? "Run /link in Discord." : "Mention the agent in Slack.")
                    SecureField("Paste link", text: $input)
                        .accessibilityLabel("Link from \(service.name)")
                        .autocorrectionDisabled().textInputAutocapitalization(.never)
                    if !input.isEmpty && ticket == nil {
                        Text("Use the full \(service.name) link for this server.").font(.footnote)
                    }
                    Button("Review") { Task { await submit(nil) } }.disabled(ticket == nil)
                }
                if busy { ProgressView() }
            }
            .disabled(busy)
            .navigationTitle("Link \(service.name)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Close") { dismiss() }.disabled(busy) }
        }
        .interactiveDismissDisabled(busy)
    }

    private func submit(_ consent: ChannelConsent.Preview?) async {
        guard !busy, let ticket, consent?.canAccept(service) != false else { return }
        busy = true
        defer { busy = false }
        do {
            var fields: [String: JSONValue] = ["ticket": .string(ticket)]
            if let consent { fields["revision"] = .string(consent.revision) }
            let result: ChannelConsent = try await client.write(["channels", "links", consent == nil ? "preview" : "accept"],
                                                               .post, fields)
            guard result.ok, let value = result.value, value.expires > Date(),
                  (service == .discord ? value.provider == "discord" : value.provider == nil),
                  (consent == nil || ["accepted", "active"].contains(value.state)) else {
                throw LibreChatProtocolError.invalidResponse
            }
            preview = value
        } catch LibreChatProtocolError.unauthorized { await client.onUnauthorized() }
        catch { failed = true }
    }
}
