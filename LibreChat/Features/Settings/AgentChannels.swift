import LibreChatDomain
import LibreChatProtocol
import SwiftUI

struct DiscordBindings: View {
    private struct Row: Decodable, Sendable {
        let installationId, serverName, externalChannelId: String
        let channelName: String?
    }
    private struct Page: Decodable, Sendable { let bindings: [Row]; let next: String? }
    private struct Status: Decodable, Sendable {
        struct Inspection: Decodable, Sendable {
            let applicationRevision, installationRevision: String
            let canAssign: Bool
        }
        let inspection: Inspection?
        let assignedToThisAgent, occupied: Bool
        let revision: String?
    }

    let client: ChannelClient
    let agent: String
    @State private var servers: [ChannelTeam] = []
    @State private var rows: [Row] = []
    @State private var server = ""
    @State private var channel = ""
    @State private var checked: Status?
    @State private var busy = true
    @State private var confirm = false
    @State private var message: String?
    @State private var refresh = UUID()
    private var path: [String] { ["channels", "discord", "agents", agent] }
    private var label: String {
        if checked?.assignedToThisAgent == true { return "Remove assignment" }
        return checked?.occupied == true ? "Replace assignment" : "Assign agent"
    }

    var body: some View {
        Form {
            if busy { ProgressView("Checking channels") }
            if let message { Text(message) }
            ForEach(rows, id: \.externalChannelId) { row in
                Button {
                    server = row.installationId
                    channel = row.externalChannelId
                } label: { LabeledContent(row.serverName, value: row.channelName ?? row.externalChannelId) }
            }
            if !servers.isEmpty {
                Picker("Server", selection: $server) {
                    Text("Choose").tag("")
                    ForEach(servers) { Text($0.title).tag($0.id) }
                }
                TextField("Channel ID", text: $channel).keyboardType(.numberPad)
                Button("Check channel") { change(inspect: true) }
                    .disabled(server.isEmpty || !ChannelRules.snowflake(channel))
                if let checked {
                    if checked.assignedToThisAgent || checked.inspection?.canAssign == true {
                        Button(label) { confirm = true }
                    } else { Text("Assignment unavailable") }
                }
            } else if rows.isEmpty && !busy && message == nil { Text("No connected servers") }
        }
        .navigationTitle("Discord")
        .onChange(of: server) { checked = nil }
        .onChange(of: channel) { checked = nil }
        .toolbar { Button("Refresh", systemImage: "arrow.clockwise") { message = nil; refresh = UUID() }.disabled(busy) }
        .disabled(busy)
        .confirmationDialog("\(label)?", isPresented: $confirm, titleVisibility: .visible) {
            Button(label, role: checked?.occupied == true ? .destructive : nil) { change(inspect: false) }
        } message: {
            Text("\(servers.first { $0.id == server }?.title ?? server) · \(channel)")
        }
        .task(id: refresh) {
            busy = true
            defer { if !Task.isCancelled { busy = false } }
            checked = nil
            rows = []
            servers = []
            do {
                let pages = try await client.pages(path + ["bindings"], next: \Page.next)
                rows = pages.flatMap(\.bindings)
                servers = try await client.teams(.discord).filter(\.active)
                if !servers.contains(where: { $0.id == server }) { server = "" }
            } catch LibreChatProtocolError.unauthorized { await client.onUnauthorized() }
            catch { message = "Couldn’t load Discord channels." }
        }
    }

    private func change(inspect: Bool) {
        guard !busy else { return }
        busy = true
        message = nil
        let target = ["installationId": server, "externalChannelId": channel]
        Task {
            defer { busy = false }
            do {
                let route = path + ["binding"]
                if inspect {
                    checked = nil
                    let status: Status = try await client.read(route, target.merging(["inspect": "true"]) { _, rhs in rhs })
                    guard status.inspection != nil, !status.occupied || status.revision != nil,
                          server == target["installationId"], channel == target["externalChannelId"] else {
                        throw LibreChatProtocolError.invalidResponse
                    }
                    checked = status
                } else if let checked, let inspection = checked.inspection {
                    var fields = target.mapValues(JSONValue.string)
                    fields["applicationRevision"] = .string(inspection.applicationRevision)
                    fields["installationRevision"] = .string(inspection.installationRevision)
                    if let revision = checked.revision { fields["expectedRevision"] = .string(revision) }
                    let _: EmptyResponse = try await client.write(route, checked.assignedToThisAgent ? .delete : .put, fields)
                    refresh = UUID()
                }
            } catch LibreChatProtocolError.unauthorized { await client.onUnauthorized() }
            catch {
                checked = nil
                message = "Check access and try again."
                if !inspect { refresh = UUID() }
            }
        }
    }
}

struct SlackBindings: View {
    private struct Connection: Identifiable, Decodable, Sendable {
        let channelId, createdBy, status, credentialMode, revision: String
        let workspaceId, threadContext: String?
        var id: String { channelId }
    }
    let client: ChannelClient
    let agent: String
    @State private var teams: [ChannelTeam] = []
    @State private var connections: [Connection] = []
    @State private var useWorkspace = false
    @State private var workspace = ""
    @State private var mode = "per_user"
    @State private var context = "everyone"
    @State private var busy = true
    @State private var failed = false
    @State private var message: String?
    @State private var refresh = UUID()
    @State private var remove: Connection?
    @State private var activating: Connection?
    private var path: [String] { ["agents", agent, "channels"] }
    private var available: [ChannelTeam] { teams.filter { $0.active && $0.canManageBot == true } }

    var body: some View {
        Form {
            if let message { Text(message) }
            if busy { ProgressView() }
            if failed { Button("Couldn’t load connections. Retry") { refresh = UUID() } }
            else {
                ForEach(connections) { row in
                    Section(teams.first { $0.id == row.workspaceId }?.title ?? "Slack") {
                        Text(row.status.replacingOccurrences(of: "_", with: " ").capitalized)
                        if row.createdBy == client.owner.account.rawValue && row.status != "deleting" {
                            let route = path + [row.id]
                            if row.workspaceId == nil {
                                LabeledContent("Identity", value: row.credentialMode == "shared" ? "Shared" : "Per user")
                                if row.status == "disabled" {
                                    Button(row.credentialMode == "shared" ? "Use per user" : "Use shared identity") {
                                        save(route, .patch, ["credentialMode": .string(row.credentialMode == "shared" ? "per_user" : "shared"),
                                                             "revision": .string(row.revision)])
                                    }
                                }
                                if row.status == "active" { Button("Disable") { save(route, .patch, ["status": .string("disabled")]) } }
                                else { Button("Activate") { activating = row } }
                            } else if let team = available.first(where: { $0.id == row.workspaceId }) {
                                NavigationLink("Channel routes") {
                                    WorkspaceSettings(client: client, team: team, manager: false, configured: useWorkspace) {
                                        refresh = UUID()
                                    }
                                }
                            }
                            Button("Delete connection", role: .destructive) { remove = row }
                        }
                    }
                }
                Section("Connect agent") {
                    if useWorkspace && available.isEmpty {
                        Text("No available workspaces. Check Slack in Settings.")
                    }
                    if useWorkspace {
                        Picker("Workspace", selection: $workspace) {
                            Text("Choose").tag("")
                            ForEach(available) { team in
                                Text([team.title, team.appName].compactMap { $0 }.joined(separator: " · ")).tag(team.id)
                            }
                        }
                    } else {
                        Picker("Identity", selection: $mode) {
                            Text("Per user").tag("per_user")
                            Text("Shared").tag("shared")
                        }
                    }
                    Picker("Thread context", selection: $context) {
                        Text("Everyone").tag("everyone")
                        Text("Own messages").tag("own")
                        Text("Off").tag("off")
                    }
                    Button("Connect") {
                        if useWorkspace {
                            save(path + ["workspace-connections"], .post,
                                 ["workspaceId": .string(workspace), "threadContext": .string(context)])
                        } else {
                            save(path, .post, ["type": .string("slack"), "credentialMode": .string(mode),
                                              "threadContext": .string(context)])
                        }
                    }.disabled(useWorkspace && !available.contains { $0.id == workspace })
                }
            }
        }
        .navigationTitle("Slack")
        .toolbar { Button("Refresh", systemImage: "arrow.clockwise") { message = nil; refresh = UUID() }.disabled(busy) }
        .disabled(busy)
        .sheet(item: $activating, onDismiss: { refresh = UUID() }) { row in
            SlackActivation(client: client, route: path + [row.id])
        }
        .alert("Delete connection?", isPresented: Binding(get: { remove != nil }, set: { if !$0 { remove = nil } }),
               presenting: remove) { row in
            Button("Delete", role: .destructive) { save(path + [row.id], .delete, [:]) }
            Button("Cancel", role: .cancel) {}
        }
        .task(id: refresh) {
            busy = true
            failed = false
            defer { if !Task.isCancelled { busy = false } }
            do {
                let pages = try await client.pages(ChatProvider.slack.teams, next: \ChannelPage.next)
                useWorkspace = pages.first?.configured == true
                teams = pages.flatMap { $0.workspaces ?? [] }
                if !available.contains(where: { $0.id == workspace }) { workspace = "" }
                connections = try await client.read(path)
            } catch LibreChatProtocolError.unauthorized { await client.onUnauthorized() }
            catch { failed = true }
        }
    }

    private func save(_ route: [String], _ method: HTTPMethod, _ fields: [String: JSONValue]) {
        guard !busy else { return }
        busy = true
        message = nil
        Task {
            do { let _: EmptyResponse = try await client.write(route, method, fields) }
            catch LibreChatProtocolError.unauthorized { await client.onUnauthorized(); return }
            catch { message = "Couldn’t confirm the change." }
            refresh = UUID()
        }
    }
}

private struct SlackActivation: View {
    let client: ChannelClient
    let route: [String]
    @Environment(\.dismiss) private var dismiss
    @State private var manifest: JSONValue?
    @State private var app = ""
    @State private var bot = ""
    @State private var signing = ""
    @State private var busy = false
    @State private var failed = false

    var body: some View {
        NavigationStack {
            Form {
                if failed { Text("Couldn’t confirm setup. Close to reload.") }
                else if let manifest, let data = try? JSONEncoder().encode(manifest) {
                    DisclosureGroup("App manifest") {
                        Text(String(decoding: data, as: UTF8.self)).font(.footnote.monospaced()).textSelection(.enabled)
                    }
                    TextField("App ID", text: $app)
                    SecureField("Bot token", text: $bot)
                    SecureField("Signing secret", text: $signing)
                    Button("Activate") { submit() }
                        .disabled(app.isEmpty || bot.isEmpty ||
                                  (manifest["settings"]?["socket_mode_enabled"]?.boolValue == false && signing.isEmpty))
                } else { ProgressView() }
            }
            .autocorrectionDisabled().textInputAutocapitalization(.never)
            .disabled(busy)
            .navigationTitle("Activate Slack")
            .toolbar { Button("Close") { dismiss() }.disabled(busy) }
            .task {
                do { manifest = try await client.read(route + ["manifest"]) }
                catch LibreChatProtocolError.unauthorized { await client.onUnauthorized() }
                catch { failed = true }
            }
        }.interactiveDismissDisabled(busy)
    }

    private func submit() {
        guard !busy else { return }
        busy = true
        var fields: [String: JSONValue] = ["appId": .string(app), "botToken": .string(bot)]
        if !signing.isEmpty { fields["signingSecret"] = .string(signing) }
        bot = ""
        signing = ""
        Task {
            defer { busy = false }
            do {
                let _: EmptyResponse = try await client.write(route, .patch, ["slack": .object(fields)])
                dismiss()
            } catch LibreChatProtocolError.unauthorized { await client.onUnauthorized() }
            catch { failed = true }
        }
    }
}
