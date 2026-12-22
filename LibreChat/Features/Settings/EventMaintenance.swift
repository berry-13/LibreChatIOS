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
        struct Shape: Decodable, Sendable {
            let filters, actors: [String]
            let watch, bots: Bool
            let conditions: Bool?
        }
        let kind: String?
        let shape: Shape?
        var dimensions: [String] { shape?.filters ?? (provider == "github" ? ["repositories"] : []) }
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
    @State private var events: [String] = []
    @State private var inputs: [String: String] = [:]
    @State private var rules: [EventRule] = []
    @State private var match = "all"
    @State private var actor = ""
    @State private var bots = false
    @State private var watch = false
    @State private var prompt = ""
    @State private var enabled = false
    @State private var busy = true
    @State private var failed = false
    @State private var confirm = false
    @State private var discard = false
    @State private var validation: String?
    private var modified: Bool {
        guard let item else { return !prompt.isEmpty || !source.isEmpty || !agent.isEmpty || enabled }
        return prompt != item.prompt || enabled != item.enabled || events != item.events ||
            filters != (item.filters ?? [:]) || watch != (item.watch ?? false) || bots != (item.bots ?? false) ||
            actor != (item.actors ?? "") || match != (item.when?.match ?? "all") ||
            rules.map(\.encoded) != (item.when?.rules.map(\.encoded) ?? [])
    }
    private var selected: Source? { sources.first { $0.id == source } }
    private var canEdit: Bool { parent.context.create && (item == nil || item?.revision != nil) }
    private var names: [String] { EventRule.fields(events) }
    private var filters: [String: [String]] {
        var result = item?.filters ?? [:]
        for (key, value) in inputs {
            if value == item?.filters?[key]?.joined(separator: "\n") { continue }
            let lines = EventRule.lines(value)
            result[key] = lines.isEmpty ? nil : lines
        }
        return result
    }
    private var problem: String? {
        guard let selected else { return nil }
        if events.isEmpty { return "Choose at least one event." }
        if selected.kind == "github_token", filters["repositories"] == nil { return "Enter an owner/repository." }
        for (key, values) in filters where !EventRule.valid(values, key: key) {
            return key == "types" ? "Use up to 50 names like invoice.paid or invoice.*." : "Use up to 50 values of 256 characters each."
        }
        if selected.shape?.conditions == true {
            if rules.count > parent.ruleLimit { return "Remove extra conditions." }
            if rules.contains(where: { !names.contains($0.field) || $0.encoded == nil }) {
                return "Check the fields and values in Conditions."
            }
        }
        return nil
    }
    private var valid: Bool {
        guard (1...32000).contains(prompt.trimmingCharacters(in: .whitespacesAndNewlines).utf16.count),
              problem == nil else { return false }
        return item != nil || (!agent.isEmpty && selected != nil)
    }

    @ViewBuilder private func options(_ choice: Source) -> some View {
        eventChoices(choice)
        dimensions(choice)
        if choice.shape?.conditions == true { conditions }
        if let problem { Text(problem).foregroundStyle(.secondary) }
        else if enabled && filters.isEmpty && rules.isEmpty {
            Text("All matching events can start a run.").font(.footnote)
        }
    }

    private func eventChoices(_ choice: Source) -> some View {
        let options: [String] = choice.events + events.filter { !choice.events.contains($0) }
        return Section("Events") {
            ForEach(options, id: \.self) { event in
                Toggle(EventRule.label(event), isOn: Binding(get: { events.contains(event) }, set: { on in
                    if on { events.append(event) } else { events.removeAll { $0 == event } }
                }))
            }
            if choice.shape?.watch == true { Toggle("Allow pull request watches", isOn: $watch) }
        }
    }

    private func dimensions(_ choice: Source) -> some View {
        Section {
            let actors = (choice.shape?.actors ?? []).filter { parent.actors?.contains($0) ?? true }
            if actors.count > 1 {
                Picker("Who can trigger", selection: $actor) {
                    if item == nil { Text("Server default").tag("") }
                    ForEach(actors, id: \.self) { value in
                        Text(value == "write" ? "Writers" : value == "linked" ? "Linked accounts" : "Anyone").tag(value)
                    }
                    if !actor.isEmpty && !actors.contains(actor) { Text(actor).tag(actor) }
                }
            }
            if choice.shape?.bots == true { Toggle("Include bots", isOn: $bots) }
            ForEach(choice.dimensions, id: \.self) { key in
                VStack(alignment: .leading) {
                    Text(EventRule.label(key)).font(.subheadline)
                    TextField(key == "types" ? "invoice.*" : key == "repositories" ? "owner/repository" : "Any",
                              text: Binding(get: { inputs[key] ?? "" }, set: { inputs[key] = $0 }),
                              axis: .vertical)
                        .accessibilityLabel(EventRule.label(key))
                        .autocorrectionDisabled().textInputAutocapitalization(.never)
                }
            }
        } header: { Text("Filters") } footer: { Text("One value per line. Empty filters match everything.") }
    }

    private var conditions: some View {
        Section("Conditions") {
            if rules.count > 1 {
                Picker("Match", selection: $match) {
                    Text("All").tag("all")
                    Text("Any").tag("any")
                }
            }
            ForEach($rules) { $rule in
                EventConditionRow(rule: $rule, names: names) {
                    let id = rule.id
                    rules.removeAll { $0.id == id }
                }
            }
            if let first = names.first, rules.count < parent.ruleLimit {
                Button("Add condition", systemImage: "plus") { rules.append(EventRule(field: first)) }
            }
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                if busy { ProgressView() }
                else if failed { Text("Couldn’t verify the subscription. Close to reload.") }
                else {
                    if item == nil {
                        Picker("Agent", selection: $agent) {
                            Text("Choose").tag("")
                            ForEach(agents) { Text($0.name).tag($0.id.rawValue) }
                        }
                        Picker("Connection", selection: $source) {
                            Text("Choose").tag("")
                            ForEach(sources) { Text($0.account).tag($0.id) }
                        }.onChange(of: source) {
                            events = Array(selected?.events.prefix(1) ?? [])
                            inputs = [:]
                            rules = []
                            watch = false
                            bots = false
                            actor = ""
                            match = "all"
                        }
                        if agents.isEmpty { Text("Create an agent first.") }
                        if sources.isEmpty { Text("Add a source in Event connections first.") }
                    }
                    if let selected { options(selected).disabled(!canEdit) }
                    else if item != nil && canEdit { Text("Connection unavailable. Event settings are unchanged.") }
                    Section("Instructions") {
                        TextField("Prompt", text: $prompt, axis: .vertical).lineLimit(3...12)
                        Toggle("Enabled", isOn: $enabled)
                    }.disabled(!canEdit)
                    if prompt.utf16.count > 32000 { Text("Use up to 32,000 characters.") }
                    if item != nil { Button("Delete subscription", role: .destructive) { confirm = true } }
                }
            }
            .navigationTitle("Subscription")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(canEdit && !failed ? "Cancel" : "Close") {
                        if modified && !failed { discard = true } else { dismiss() }
                    }.disabled(busy)
                }
                ToolbarItem(placement: .confirmationAction) {
                    if canEdit && !failed {
                        Button("Save") { save(remove: false) }.disabled(busy || !valid || !modified)
                    }
                }
            }
            .confirmationDialog("Discard changes?", isPresented: $discard, titleVisibility: .visible) {
                Button("Discard changes", role: .destructive) { dismiss() }
            }
            .alert("Couldn’t save subscription", isPresented: Binding(
                get: { validation != nil }, set: { if !$0 { validation = nil } }
            )) { Button("OK") {} } message: { Text(validation ?? "") }
            .confirmationDialog("Delete subscription?", isPresented: $confirm, titleVisibility: .visible) {
                Button("Delete", role: .destructive) { save(remove: true) }
            }
            .task {
                defer { busy = false }
                if let item {
                    prompt = item.prompt
                    enabled = item.enabled
                    source = item.connection ?? ""
                    inputs = (item.filters ?? [:]).mapValues { $0.joined(separator: "\n") }
                    events = item.events
                    rules = item.when?.rules ?? []
                    match = item.when?.match ?? "all"
                    actor = item.actors ?? ""
                    bots = item.bots ?? false
                    watch = item.watch ?? false
                    if !canEdit { return }
                }
                do {
                    let request: APIRequest<Choices> = try ChannelAPI.request(["agents", "events", "connections"])
                    let choices = try await parent.repository.readEvents(request, in: parent.context)
                    sources = choices.connections.filter { $0.status == "active" && !$0.events.isEmpty }
                    if item != nil { return }
                    var cursor: String?
                    var seen = Set<String>()
                    repeat {
                        let page = try await parent.repository.agents(cursor: cursor, limit: 50)
                        try Task.checkCancellation()
                        agents += page.agents
                        cursor = page.nextCursor
                        if cursor != nil && seen.count >= 100 { throw LibreChatProtocolError.invalidResponse }
                    } while cursor.map({ seen.insert($0).inserted }) == true
                } catch LibreChatProtocolError.unauthorized { await parent.onUnauthorized() }
                catch { failed = item == nil }
            }
        }.interactiveDismissDisabled(busy || (!failed && modified))
    }

    private func save(remove: Bool) {
        guard !busy, remove ? item != nil : canEdit && modified && valid else { return }
        busy = true
        Task {
            defer { busy = false }
            var fields: [String: JSONValue] = ["prompt": .string(prompt), "enabled": .bool(enabled)]
            let path = ["agents", "events", "subscriptions"] + (item.map { [$0.id] } ?? [])
            if let revision = item?.revision { fields["expectedRevision"] = .number(Double(revision)) }
            else if item == nil {
                fields["connection"] = .string(source)
                fields["agentId"] = .string(agent)
            }
            if selected != nil {
                if events != item?.events { fields["events"] = .array(events.map(JSONValue.string)) }
                if filters != (item?.filters ?? [:]) {
                    fields["filters"] = .object(filters.mapValues { .array($0.map(JSONValue.string)) })
                }
                if selected?.shape?.watch == true && watch != (item?.watch ?? false) { fields["watch"] = .bool(watch) }
                if selected?.shape?.bots == true && bots != (item?.bots ?? false) { fields["bots"] = .bool(bots) }
                if !actor.isEmpty && actor != item?.actors { fields["actors"] = .string(actor) }
                if selected?.shape?.conditions == true {
                    let values = rules.compactMap(\.encoded)
                    if values != (item?.when?.rules.compactMap(\.encoded) ?? []) || match != (item?.when?.match ?? "all") {
                        fields["when"] = values.isEmpty ? .null : .object(["match": .string(match), "rules": .array(values)])
                    }
                }
            }
            do {
                let request: APIRequest<EmptyResponse> = try ChannelAPI.request(path,
                    method: remove ? .delete : item == nil ? .post : .patch, fields: remove ? [:] : fields)
                try await parent.repository.changeEvent(request, context: parent.context)
                dismiss()
            } catch LibreChatProtocolError.unauthorized { await parent.onUnauthorized() }
            catch LibreChatProtocolError.httpStatus(400, _, _) where !remove {
                validation = "Check your event choices, conditions and filters."
            } catch { failed = true }
        }
    }
}

private struct EventConditionRow: View {
    @Binding var rule: EventRule
    let names: [String]
    let remove: () -> Void

    var body: some View {
        VStack(alignment: .leading) {
            Picker("Field", selection: $rule.field) {
                if !names.contains(rule.field) { Text("Unavailable").tag(rule.field) }
                ForEach(names, id: \.self) { Text(EventRule.label($0)).tag($0) }
            }.onChange(of: rule.field) { rule.op = "exists"; rule.text = "" }
            Picker("Comparison", selection: $rule.op) {
                ForEach(rule.operations, id: \.self) { key in
                    Text(key == "gt" ? "Greater than" : key == "lt" ? "Less than" : EventRule.label(key)).tag(key)
                }
            }
            if rule.needsValue {
                if rule.field == "bot" {
                    Picker("Value", selection: $rule.text) {
                        Text("Choose").tag("")
                        Text("Yes").tag("true")
                        Text("No").tag("false")
                    }
                } else {
                    TextField(rule.many ? "One value per line" : "Value", text: $rule.text, axis: .vertical)
                        .autocorrectionDisabled().textInputAutocapitalization(.never)
                }
            }
            Button("Remove condition", role: .destructive, action: remove).buttonStyle(.borderless)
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
                        Text(EventRule.label(letter.code))
                        Text(automationDate(letter.createdAt)).foregroundStyle(.secondary)
                        if manage && (letter.requeueable || letter.dismissable) {
                            Button("Manage") { selection = letter }
                                .accessibilityLabel("Manage \(letter.event ?? "delivery") from \(automationDate(letter.createdAt))")
                        }
                    }
                }
                if offset > 0 { Button("Previous") { offset -= 10; refresh = UUID() } }
                if offset + 10 < page.total { Button("Next") { offset += 10; refresh = UUID() } }
            }
            if failed { Button("Couldn’t verify deliveries. Reload") { failed = false; refresh = UUID() } }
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
