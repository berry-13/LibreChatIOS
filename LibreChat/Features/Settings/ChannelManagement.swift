import LibreChatProtocol
import SwiftUI

struct ChannelApp: Decodable, Identifiable, Sendable {
    let applicationId, appId, clientId, name, healthStatus: String?
    let revision: String
    let manifest: JSONValue?
    var id: String { applicationId ?? appId ?? "" }
}

struct ChannelTeam: Decodable, Identifiable, Sendable {
    let installationId, applicationId, workspaceId, name, teamName, appName, state, status: String?
    let revision: String
    let canManageBot: Bool?
    let missingScopes: [String]?
    var id: String { installationId ?? workspaceId ?? "" }
    var title: String { name ?? teamName ?? id }
    var active: Bool { (state ?? status) == "active" }
}

struct ChannelPage: Decodable, Sendable {
    let applications, apps: [ChannelApp]?
    let guilds, workspaces: [ChannelTeam]?
    let configured, canManage: Bool?
    let next: String?
    let setup: JSONValue?
}

extension ChatProvider {
    var teams: [String] { self == .discord ? ["channels", "discord", "guilds"] : ["channels", "workspaces"] }
    var apps: [String] { self == .discord ? ["channels", "discord", "apps"] : teams + ["apps"] }
}

extension ChannelClient {
    @MainActor func pages<T: Decodable & Sendable>(_ path: [String], next: KeyPath<T, String?>) async throws -> [T] {
        var seen = Set<String>()
        var pages = [T]()
        var query = [String: String]()
        while true {
            let page: T = try await read(path, query)
            pages.append(page)
            guard let cursor = page[keyPath: next] else { return pages }
            guard !cursor.isEmpty, seen.insert(cursor).inserted, seen.count < 100 else {
                throw LibreChatProtocolError.invalidResponse
            }
            query["cursor"] = cursor
        }
    }

    @MainActor func teams(_ service: ChatProvider) async throws -> [ChannelTeam] {
        let pages = try await pages(service.teams, next: \ChannelPage.next)
        return pages.flatMap { $0.guilds ?? $0.workspaces ?? [] }.filter { !$0.id.isEmpty }
    }
}

struct ChannelManagement: View {
    let client: ChannelClient
    let service: ChatProvider
    @State private var teams: [ChannelTeam] = []
    @State private var apps: [ChannelApp] = []
    @State private var setup: JSONValue?
    @State private var manager = false
    @State private var configured = false
    @State private var editor: AppEditor?
    @State private var refresh = UUID()
    @State private var failed = false
    @State private var loading = true

    private struct AppEditor: Identifiable {
        let id = UUID()
        let app: ChannelApp?
    }

    var body: some View {
        Section {
            if loading { ProgressView("Checking setup") }
            else if failed { Button("Retry setup") { refresh = UUID() } }
            else {
                if manager {
                    ForEach(apps) { app in
                        Button {
                            editor = AppEditor(app: app)
                        } label: {
                            VStack(alignment: .leading) {
                                Text(app.name ?? app.id)
                                if app.healthStatus != nil { Text("Reconnect required").foregroundStyle(.secondary) }
                            }
                        }
                    }
                    if configured {
                        Button("Add app", systemImage: "plus") { editor = AppEditor(app: nil) }
                    }
                }
                if manager || !teams.isEmpty {
                    ForEach(teams) { team in
                        if service == .slack && (manager || team.canManageBot == true) {
                            NavigationLink {
                                WorkspaceSettings(client: client, team: team, manager: manager, configured: configured) { refresh = UUID() }
                            } label: { teamRow(team) }
                        } else if service == .discord && manager && team.active {
                            NavigationLink {
                                DisconnectServer(client: client, team: team) { refresh = UUID() }
                            } label: { teamRow(team) }
                        } else { teamRow(team) }
                    }
                }
            }
        } header: {
            if manager || !teams.isEmpty { Text("Apps and connections") }
        } footer: {
            if manager {
                Text(configured ? "Complete installation in LibreChat on the web." : "Unavailable on this deployment.")
            }
        }
        .task(id: refresh) {
            loading = true
            failed = false
            defer { if !Task.isCancelled { loading = false } }
            do {
                let pages = try await client.pages(service.apps, next: \ChannelPage.next)
                let installed = try await client.teams(service)
                try Task.checkCancellation()
                teams = installed
                manager = service == .discord || pages.first?.canManage == true
                configured = service == .discord || pages.first?.configured == true
                setup = pages.first?.setup
                apps = pages.flatMap { $0.applications ?? $0.apps ?? [] }.filter { !$0.id.isEmpty }
            } catch LibreChatProtocolError.unauthorized { await client.onUnauthorized() }
            catch LibreChatProtocolError.httpStatus(let status, _, _) where [403, 404].contains(status) {
                manager = false
                teams = []
            } catch { failed = true }
        }
        .sheet(item: $editor, onDismiss: { refresh = UUID() }) { item in
            NavigationStack {
                ChannelAppForm(client: client, service: service, app: item.app, setup: setup)
            }
        }
    }

    private func teamRow(_ team: ChannelTeam) -> some View {
        VStack(alignment: .leading) {
            Text(team.title)
            if let app = team.appName { Text(app).foregroundStyle(.secondary) }
            if !team.active { Text("Disconnected").foregroundStyle(.secondary) }
            if team.missingScopes?.isEmpty == false { Text("Reconnect required") }
        }
    }
}

private struct ChannelAppForm: View {
    let client: ChannelClient
    let service: ChatProvider
    let app: ChannelApp?
    let setup: JSONValue?
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var id = ""
    @State private var clientID = ""
    @State private var first = ""
    @State private var second = ""
    @State private var command: String?
    @State private var busy = false
    @State private var failed = false
    @State private var removing = false

    private var discord: Bool { service == .discord }
    private var valid: Bool {
        ChannelRules.validApp(service, id: id, client: clientID) && name.utf16.count <= 100 &&
            [first, second].allSatisfy {
                $0.utf16.count <= 512 && ($0.isEmpty ? app != nil : !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
    }

    var body: some View {
        Form {
            if failed {
                Text("Couldn’t confirm the change. Close to reload.")
            } else {
                Section {
                    TextField("Name", text: $name)
                    TextField(discord ? "Application ID" : "App ID", text: $id).disabled(app != nil)
                    if !discord { TextField("Client ID", text: $clientID) }
                    SecureField("Client secret", text: $first)
                    SecureField(discord ? "Bot token" : "Signing secret", text: $second)
                } footer: {
                    if app != nil { Text("Leave credentials blank to keep them.") }
                }
                .textInputAutocapitalization(.never).autocorrectionDisabled()
                if let url = setup?[discord ? "oauthCallbackUrl" : "redirectUri"]?.stringValue {
                    Section("Redirect URL") { Text(url).textSelection(.enabled) }
                }
                if !discord, let manifest = app?.manifest ?? setup?["manifest"],
                   let data = try? JSONEncoder().encode(manifest) {
                    DisclosureGroup("App manifest") {
                        Text(String(decoding: data, as: UTF8.self)).font(.footnote.monospaced()).textSelection(.enabled)
                    }
                }
                if let app {
                    if discord {
                        Section("Commands") {
                            if let command { Text(command.capitalized) }
                            Button("Register commands") { Task { await register(app, update: true) } }
                        }
                    }
                    Button("Remove app", role: .destructive) { removing = true }
                }
                if busy { ProgressView() }
            }
        }
        .navigationTitle(app == nil ? "Add app" : "Edit app")
        .navigationBarTitleDisplayMode(.inline)
        .disabled(busy)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() }.disabled(busy) }
            ToolbarItem(placement: .confirmationAction) {
                Button("Save") { Task { await save(remove: false) } }.disabled(!valid || failed || busy)
            }
        }
        .confirmationDialog("Remove this app?", isPresented: $removing, titleVisibility: .visible) {
            Button("Remove app", role: .destructive) { Task { await save(remove: true) } }
        } message: {
            Text(app?.name ?? id)
        }
        .interactiveDismissDisabled(busy)
        .task {
            name = app?.name ?? ""
            id = app?.id ?? ""
            clientID = app?.clientId ?? ""
            if discord, let app { await register(app, update: false) }
        }
    }

    private func register(_ app: ChannelApp, update: Bool) async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        do {
            let path = service.apps + [app.id, "commands"]
            let result: JSONValue
            if update { result = try await client.write(path, .post, ["revision": .string(app.revision)]) }
            else { result = try await client.read(path, ["revision": app.revision]) }
            command = result["state"]?.stringValue
        } catch LibreChatProtocolError.unauthorized { await client.onUnauthorized() }
        catch { command = "Unavailable" }
    }

    private func save(remove: Bool) async {
        guard !busy, remove || valid else { return }
        busy = true
        defer { busy = false }
        do {
            if remove, let app {
                let path = service.apps + [app.id] + (discord ? [] : ["remove"])
                let _: EmptyResponse = try await client.write(path, discord ? .delete : .post,
                                                               ["revision": .string(app.revision)])
            } else {
                var body: [String: JSONValue] = [discord ? "applicationId" : "appId": .string(id), "name": .string(name)]
                if !discord { body["clientId"] = .string(clientID) }
                if !first.isEmpty { body["clientSecret"] = .string(first) }
                if !second.isEmpty { body[discord ? "botToken" : "signingSecret"] = .string(second) }
                first = ""
                second = ""
                if let app { body["expectedRevision"] = .string(app.revision) }
                let result: ChannelApp = try await client.write(service.apps, .put, body)
                guard result.id == id else { throw LibreChatProtocolError.invalidResponse }
            }
            dismiss()
        } catch LibreChatProtocolError.unauthorized { await client.onUnauthorized() }
        catch { failed = true }
    }
}

private struct DisconnectServer: View {
    let client: ChannelClient
    let team: ChannelTeam
    let changed: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var confirm = false
    @State private var busy = false
    @State private var failed = false

    var body: some View {
        Form {
            if failed { Text("Couldn’t confirm the change. Reopen to check.") }
            Button("Disconnect", role: .destructive) { confirm = true }.disabled(busy || failed)
        }
        .navigationTitle(team.title)
        .confirmationDialog("Disconnect this server?", isPresented: $confirm, titleVisibility: .visible) {
            Button("Disconnect", role: .destructive) {
                Task {
                    busy = true
                    defer { busy = false }
                    do {
                        let _: EmptyResponse = try await client.write(ChatProvider.discord.teams + [team.id], .delete,
                                                                       ["revision": .string(team.revision)])
                        dismiss()
                        changed()
                    } catch LibreChatProtocolError.unauthorized { await client.onUnauthorized() }
                    catch { failed = true }
                }
            }
        }
    }
}
