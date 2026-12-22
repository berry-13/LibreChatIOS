import LibreChatDomain
import LibreChatProtocol
import SwiftUI

struct SubscriptionSelection: Identifiable {
    let id = UUID()
    let item: AgentSubscriptions.Item?
}

struct SubscriptionEditor: View {
    private struct Source: Identifiable, Decodable, Sendable {
        let id, provider, account, status: String
        var events: [String] {
            switch provider {
            case "webhook": return ["webhook.received"]
            case "github": return ["pull_request_review.submitted", "pull_request_review_comment.created",
                                    "issue_comment.created", "check_suite.completed", "pull_request.closed",
                                    "issues.opened", "issues.reopened", "issues.commented"].map { "github." + $0 }
            case "linear": return ["issue.create", "issue.update", "comment.create", "agent_session.created",
                                    "agent_session.prompted"].map { "linear." + $0 }
            default: return []
            }
        }
    }
    private struct Choices: Decodable, Sendable { let connections: [Source] }
    let parent: EventActivityView
    let item: AgentSubscriptions.Item?
    @Environment(\.dismiss) private var dismiss
    @State private var sources: [Source] = []
    @State private var agents: [ChatAgentSummary] = []
    @State private var agent = ""
    @State private var source = ""
    @State private var event = ""
    @State private var repository = ""
    @State private var prompt = ""
    @State private var enabled = false
    @State private var busy = true
    @State private var failed = false
    @State private var confirm = false
    private var selected: Source? { sources.first { $0.id == source } }
    private var canEdit: Bool { parent.context.create && (item == nil || item?.revision != nil) }
    private var valid: Bool {
        guard (1...32000).contains(prompt.trimmingCharacters(in: .whitespacesAndNewlines).utf16.count) else { return false }
        return item != nil || (!agent.isEmpty && selected?.events.contains(event) == true &&
            (selected?.provider != "github" || repository.split(separator: "/").count == 2))
    }

    var body: some View {
        NavigationStack {
            Form {
                if busy { ProgressView() }
                else if failed { Text("Couldn’t confirm the current state. Close to reload.") }
                else {
                    if item == nil {
                        Picker("Agent", selection: $agent) {
                            Text("Choose").tag("")
                            ForEach(agents) { Text($0.name).tag($0.id.rawValue) }
                        }
                        Picker("Connection", selection: $source) {
                            Text("Choose").tag("")
                            ForEach(sources) { Text($0.account).tag($0.id) }
                        }.onChange(of: source) { event = selected?.events.first ?? "" }
                        if let selected {
                            Picker("Event", selection: $event) {
                                ForEach(selected.events, id: \.self) { Text($0).tag($0) }
                            }
                            if selected.provider == "github" { TextField("Owner/repository", text: $repository).autocorrectionDisabled().textInputAutocapitalization(.never) }
                            else { Text("All matching deliveries on this connection can start a run when enabled.").font(.footnote) }
                        } else if sources.isEmpty { Text("Add an active event connection first.") }
                    }
                    Section("Instructions") {
                        TextField("Prompt", text: $prompt, axis: .vertical).lineLimit(3...12)
                        Toggle("Enabled", isOn: $enabled)
                    }.disabled(!canEdit)
                    if canEdit { Button("Save") { save(remove: false) }.disabled(!valid) }
                    if item != nil { Button("Delete subscription", role: .destructive) { confirm = true } }
                }
            }
            .navigationTitle("Subscription")
            .toolbar { Button("Close") { dismiss() }.disabled(busy) }
            .confirmationDialog("Delete subscription?", isPresented: $confirm, titleVisibility: .visible) {
                Button("Delete", role: .destructive) { save(remove: true) }
            }
            .task {
                defer { busy = false }
                if let item { prompt = item.prompt; enabled = item.enabled; return }
                do {
                    let request: APIRequest<Choices> = try ChannelAPI.request(["agents", "events", "connections"])
                    let choices = try await parent.repository.readEvents(request, in: parent.context)
                    sources = choices.connections.filter { $0.status == "active" && !$0.events.isEmpty }
                    var cursor: String?
                    var seen = Set<String>()
                    repeat {
                        let page = try await parent.repository.agents(cursor: cursor, limit: 50)
                        agents += page.agents
                        cursor = page.nextCursor
                    } while cursor.map({ seen.insert($0).inserted }) == true
                } catch LibreChatProtocolError.unauthorized { await parent.onUnauthorized() }
                catch { failed = true }
            }
        }.interactiveDismissDisabled(busy)
    }

    private func save(remove: Bool) {
        guard !busy else { return }
        busy = true
        Task {
            defer { busy = false }
            var fields: [String: JSONValue] = ["prompt": .string(prompt), "enabled": .bool(enabled)]
            let path = ["agents", "events", "subscriptions"] + (item.map { [$0.id] } ?? [])
            if let revision = item?.revision { fields["expectedRevision"] = .number(Double(revision)) }
            else if item == nil {
                fields["connection"] = .string(source)
                fields["agentId"] = .string(agent)
                fields["events"] = .array([.string(event)])
                if selected?.provider == "github" {
                    fields["filters"] = .object(["repositories": .array([.string(repository)])])
                }
            }
            do {
                let request: APIRequest<EmptyResponse> = try ChannelAPI.request(path,
                    method: remove ? .delete : item == nil ? .post : .patch, fields: remove ? [:] : fields)
                try await parent.repository.changeEvent(request, context: parent.context)
                dismiss()
            } catch LibreChatProtocolError.unauthorized { await parent.onUnauthorized() }
            catch { failed = true }
        }
    }
}

struct FailedDeliveries: View {
    struct Letter: Decodable, Identifiable, Sendable {
        let id, code, createdAt: String
        let event: String?
        let requeueable, dismissable: Bool
    }
    struct Page: Decodable, Sendable { let letters: [Letter]; let total: Int }
    let parent: EventSetupView
    let manage: Bool
    @State private var page: Page?
    @State private var offset = 0
    @State private var refresh = UUID()
    @State private var busy = true
    @State private var failed = false
    @State private var selection: Letter?
    private let path = ["agents", "events", "setup", "dead"]

    var body: some View {
        List {
            if busy { ProgressView() }
            else if let page {
                if page.letters.isEmpty { Text("No failed deliveries") }
                ForEach(page.letters) { letter in
                    VStack(alignment: .leading) {
                        Text(letter.event ?? "Delivery").font(.headline)
                        Text(letter.code)
                        Text(letter.createdAt).foregroundStyle(.secondary)
                        if manage && (letter.requeueable || letter.dismissable) {
                            Button("Manage") { selection = letter }
                        }
                    }
                }
                if offset > 0 { Button("Previous") { offset -= 10; refresh = UUID() } }
                if offset + 10 < page.total { Button("Next") { offset += 10; refresh = UUID() } }
            }
            if failed { Button("Unable to confirm. Check status") { failed = false; refresh = UUID() } }
        }
        .navigationTitle("Failed deliveries")
        .confirmationDialog("Manage delivery?", isPresented: Binding(get: { selection != nil },
            set: { if !$0 { selection = nil } }), titleVisibility: .visible, presenting: selection) { letter in
            if letter.requeueable { Button("Requeue") { resolve(letter, retry: true) } }
            if letter.dismissable { Button("Dismiss", role: .destructive) { resolve(letter, retry: false) } }
        }
        .task(id: refresh) {
            busy = true
            page = nil
            defer { if !Task.isCancelled { busy = false } }
            do {
                let request: APIRequest<Page> = try ChannelAPI.request(path, query: ["limit": "10", "offset": String(offset)])
                page = try await parent.repository.setupRead(request, parent.context)
            } catch LibreChatProtocolError.unauthorized { await parent.onUnauthorized() }
            catch { failed = true }
        }
    }

    private func resolve(_ letter: Letter, retry: Bool) {
        busy = true
        Task {
            do {
                let request: APIRequest<EmptyResponse> = try ChannelAPI.request(path + [letter.id] + (retry ? ["requeue"] : []),
                                                                                method: retry ? .post : .delete)
                try await parent.repository.changeEvent(request, context: parent.context, delivery: true)
            } catch LibreChatProtocolError.unauthorized { await parent.onUnauthorized() }
            catch { failed = true }
            refresh = UUID()
        }
    }
}
