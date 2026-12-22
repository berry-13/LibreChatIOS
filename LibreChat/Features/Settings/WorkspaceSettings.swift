import LibreChatProtocol
import SwiftUI

struct WorkspaceSettings: View {
    private struct Route: Decodable, Sendable {
        let externalChannelId, channelName, agentName: String?
        let channelId, revision: String
    }
    private struct Agent: Decodable, Sendable { let channelId, name: String }
    private struct Routes: Decodable, Sendable {
        let routes: [Route]
        let agents: [Agent]
        let next: String?
    }
    private struct Choice: Decodable, Identifiable, Sendable {
        let id, name: String
        let routed: Bool
    }
    private struct Options: Decodable, Sendable { let channels: [Choice] }
    private struct Person: Decodable, Identifiable, Sendable {
        let id: String
        let name, email: String?
        var title: String { name ?? email ?? id }
    }
    private struct Access: Decodable, Sendable {
        let revision: String
        let managers: [Person]
        let maxManagers: Int
    }

    let client: ChannelClient
    let team: ChannelTeam
    let manager: Bool
    let configured: Bool
    let changed: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var busy = true
    @State private var failed = false
    @State private var routes: [Route] = []
    @State private var agents: [Agent] = []
    @State private var access: Access?
    @State private var search = ""
    @State private var people = ""
    @State private var results: [Person] = []
    @State private var choices: [Choice] = []
    @State private var gateway: Bool?
    @State private var message: String?
    @State private var confirm = false
    @State private var refresh = UUID()
    private var path: [String] { ChatProvider.slack.teams + [team.id] }
    private var retire: String { team.active ? "Disconnect" : "Remove" }

    var body: some View {
        Form {
            if busy { ProgressView() }
            if let message { Text(message) }
            if failed {
                Button("Couldn’t load workspace. Retry") { refresh = UUID() }
            } else if configured && team.active {
                if let gateway { LabeledContent("Gateway", value: gateway ? "Online" : "Not seen") }
                Button("Send test message") { write(["test"], .post, [:], notice: "Test sent.") }
                Section("Channel routes") {
                    destination("Default", channel: nil, row: routes.first { $0.externalChannelId == nil })
                    ForEach(routes.filter { $0.externalChannelId != nil }, id: \.externalChannelId) { row in
                        destination(row.channelName ?? row.externalChannelId ?? "", channel: row.externalChannelId, row: row)
                    }
                    TextField("Channel name or link", text: $search).onChange(of: search) { choices = [] }
                    Button("Find channels") { find(person: false) }
                    ForEach(choices) { option in
                        destination(option.name, channel: option.id, row: nil)
                    }
                }
                if let access {
                    Section("Bot managers") {
                        ForEach(access.managers) { person in
                            Button("Remove \(person.title)", role: .destructive) {
                                setManagers(access.managers.filter { $0.id != person.id }, revision: access.revision)
                            }
                        }
                        if access.managers.count < access.maxManagers {
                            TextField("Name or email", text: $people).onChange(of: people) { results = [] }
                            Button("Search") { find(person: true) }.disabled(people.count < 2)
                            ForEach(results) { person in
                                Button("Add \(person.title)") {
                                    setManagers(access.managers + [person], revision: access.revision)
                                }
                            }
                        }
                    }
                }
            }
            if manager {
                Button(retire, role: .destructive) { confirm = true }
            }
        }
        .navigationTitle(team.title)
        .disabled(busy)
        .task(id: refresh) { await load() }
        .confirmationDialog("\(retire) \(team.title)?", isPresented: $confirm, titleVisibility: .visible) {
            Button(retire, role: .destructive) {
                write(team.active ? [] : ["remove"], team.active ? .delete : .post,
                      ["revision": .string(team.revision)], close: true)
            }
        }
    }

    private func destination(_ title: String, channel: String?, row: Route?) -> some View {
        Menu {
            ForEach(agents, id: \.channelId) { agent in
                Button(agent.name) { assign(channel, row, agent.channelId) }.disabled(row?.channelId == agent.channelId)
            }
            if row != nil { Button("Remove route", role: .destructive) { assign(channel, row, nil) } }
        } label: {
            LabeledContent(title, value: row?.agentName ?? (row == nil ? "Choose agent" : "Assigned"))
        }
        .disabled(agents.isEmpty && row == nil)
    }

    private func assign(_ channel: String?, _ row: Route?, _ destination: String?) {
        var fields: [String: JSONValue] = [:]
        if let channel { fields["externalChannelId"] = .string(channel) }
        if let row { fields["expectedRevision"] = .string(row.revision) }
        if let destination { fields["channelId"] = .string(destination) }
        write(["routes"], destination == nil ? .delete : .put, fields)
    }

    private func setManagers(_ users: [Person], revision: String) {
        write(["managers"], .put, ["revision": .string(revision), "userIds": .array(users.map { .string($0.id) })])
    }

    private func write(_ suffix: [String], _ method: HTTPMethod, _ fields: [String: JSONValue],
                       notice: String? = nil, close: Bool = false) {
        guard !busy else { return }
        busy = true
        Task {
            do {
                let _: EmptyResponse = try await client.write(path + suffix, method, fields)
                if close { dismiss(); changed(); return }
                message = notice
            } catch LibreChatProtocolError.unauthorized { await client.onUnauthorized(); return }
            catch { message = "Couldn’t confirm the change." }
            refresh = UUID()
        }
    }

    private func find(person: Bool) {
        guard !busy else { return }
        busy = true
        message = nil
        Task {
            defer { busy = false }
            do {
                if person {
                    let found: [Person] = try await client.read(path + ["managers", "search"], ["q": people])
                    let ids = Set(access?.managers.map(\.id) ?? [])
                    results = found.filter { !ids.contains($0.id) }
                    if results.isEmpty { message = "No matches" }
                } else {
                    let found: Options = try await client.read(path + ["channels"], search.isEmpty ? [:] : ["q": search])
                    choices = found.channels.filter { !$0.routed }
                    if choices.isEmpty { message = "No available channels" }
                }
            } catch LibreChatProtocolError.unauthorized { await client.onUnauthorized() }
            catch { message = "Search unavailable." }
        }
    }

    private func load() async {
        busy = true
        failed = false
        results = []
        choices = []
        defer { if !Task.isCancelled { busy = false } }
        guard configured && team.active else { return }
        do {
            let detail: JSONValue = try await client.read(path)
            gateway = detail["gatewaySeen"]?.boolValue
            let pages = try await client.pages(path + ["routes"], next: \Routes.next)
            routes = pages.flatMap(\.routes)
            agents = pages.first?.agents ?? []
            if manager { access = try await client.read(path + ["managers"]) }
        } catch LibreChatProtocolError.unauthorized { await client.onUnauthorized() }
        catch { failed = true }
    }
}
