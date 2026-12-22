import LibreChatDomain
import LibreChatProtocol
import SwiftUI

struct ScheduleAccess: View {
    private enum Target {
        case schedule(SchedulesView, ScheduleDTO?, ScheduleDraft)
        case subscription(EventActivityView, String)
    }
    private let target: Target
    private var workspace: Bool {
        if case let .schedule(_, _, draft) = target { return draft.workspaces != nil }
        return grant?.codeWorkspaces != nil
    }
    private var canGrant: Bool {
        if case let .subscription(parent, _) = target { return parent.context.create }
        return true
    }
    init(parent: SchedulesView, original: ScheduleDTO?, draft: ScheduleDraft,
         apply: ((ScheduleAuthorization) -> Void)? = nil) {
        target = .schedule(parent, original, draft)
        self.apply = apply
    }
    init(events: EventActivityView, subscription: String) {
        target = .subscription(events, subscription)
    }
    private func unauthorized() async {
        switch target {
        case let .schedule(parent, _, _): await parent.onUnauthorized()
        case let .subscription(parent, _): await parent.onUnauthorized()
        }
    }
    private var eventFields: [String: JSONValue]? {
        guard let grant else { return nil }
        return try? ScheduleAuthorization.fields(grant: grant, hours: hours, tools: tools, allow: allow,
                                                ask: ask, everything: everything)
    }
    private var valid: Bool {
        if case .subscription = target { return eventFields != nil }
        return choice != nil
    }
    /// Without a receiver this page manages an existing grant directly.
    var apply: ((ScheduleAuthorization) -> Void)?
    @Environment(\.dismiss) private var dismiss
    @State private var grant: ScheduleGrant?
    @State private var tools = Set<String>()
    @State private var allow: [String: Set<String>] = [:]
    @State private var ask: [String: Set<String>] = [:]
    @State private var everything = false
    @State private var hours = 1
    @State private var busy = false
    @State private var failed = false
    @State private var revoke = false
    @State private var confirm = false

    private var choice: ScheduleAuthorization? {
        guard let grant, case let .schedule(_, original, draft) = target else { return nil }
        return try? ScheduleAuthorization(grant: grant, original: original, draft: draft,
                                          hours: hours, tools: tools, allow: allow, ask: ask, everything: everything)
    }

    var body: some View {
        Form {
            if failed {
                Text("Couldn’t verify access. Reload to try again.")
                Button("Reload") { Task { await load() } }
            } else if let grant {
                Section("Access") {
                    Text(grant.state.capitalized)
                    if let expiry = grant.expiresAtMs {
                        Text("Expires \(Date(timeIntervalSince1970: expiry / 1000).formatted())")
                    }
                    if grant.everything { Text("All current and future tools") }
                    ForEach(grant.codeWorkspaces ?? [], id: \.self) { workspace in
                        Text(([workspace.environmentId, workspace.workspaceId] +
                              (workspace.additionalWorkspaceIds ?? [])).joined(separator: " · "))
                    }
                    ForEach(grant.allowed.keys.sorted(), id: \.self) { server in
                        Text("\(server) · \(grant.allowed[server, default: []].joined(separator: ", "))")
                        if let asking = grant.asking[server], !asking.isEmpty {
                            Text("Ask before use: \(asking.joined(separator: ", "))").font(.subheadline)
                        }
                    }
                    if !grant.tools.allowed.isEmpty { Text(grant.tools.allowed.joined(separator: ", ")) }
                    if apply == nil && grant.revision != nil && grant.state != "revoked" {
                        Button("Revoke access", role: .destructive) { revoke = true }
                    }
                }
                if canGrant, let offer = grant.offer, offer.maxLifetimeHours > 0 {
                    Section {
                        LabeledContent("Hours") {
                            TextField("Hours", value: $hours, format: .number.grouping(.never))
                                .keyboardType(.numberPad).multilineTextAlignment(.trailing)
                        }
                        if offer.everything == true {
                            Toggle("All current and future tools", isOn: $everything)
                                .onChange(of: everything) { _, _ in
                                    tools.removeAll()
                                    ask.removeAll()
                                    allow.removeAll()
                                }
                        }
                    } footer: {
                        Text("Choose 1 to \(min(8760, offer.maxLifetimeHours)) hours. This replaces current access.")
                    }
                    if !everything {
                        if !grant.tools.offered.isEmpty {
                            Section("Agent tools") {
                                ForEach(grant.tools.offered, id: \.self) { tool in
                                    Toggle(tool, isOn: Binding(get: { tools.contains(tool) }, set: {
                                        if $0 { tools.insert(tool) } else { tools.remove(tool) }
                                    }))
                                }
                            }
                        }
                        ForEach(grant.targets) { target in
                            server(target, grant: grant)
                        }
                        if workspace && !tools.contains("execute_code") {
                            Text("Allow execute_code to use the selected workspace.")
                        }
                    }
                    Button(apply == nil ? "Grant access" : "Use these permissions") { confirm = true }
                        .disabled(!valid)
                } else if canGrant && grant.state != "unsupported" {
                    Text("No tools are available to authorize.")
                }
            } else {
                ProgressView("Loading access")
            }
        }
        .navigationTitle("Background access")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if case .subscription = target {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }.disabled(busy)
                }
            }
        }
        .interactiveDismissDisabled(busy)
        .disabled(busy)
        .task { await load() }
        .confirmationDialog("Revoke background access?", isPresented: $revoke, titleVisibility: .visible) {
            Button("Revoke access", role: .destructive) { Task { await write(revoking: true) } }
        }
        .confirmationDialog("Allow unattended use for \(hours) hours?", isPresented: $confirm, titleVisibility: .visible) {
            Button(apply == nil ? "Grant access" : "Apply when saved") { Task { await write(revoking: false) } }
        } message: {
            Text(everything ? "Includes tools added in the future." : "Only the selected tools will be allowed.")
        }
    }

    private func server(_ target: KeyMCPGrant.Target, grant: ScheduleGrant) -> some View {
        Section(target.id) {
            if let host = URL(string: target.resource.url)?.host { Text(host).foregroundStyle(.secondary) }
            Text(target.resource.credentialMode)
            if !target.resource.scopes.isEmpty { Text(target.resource.scopes.joined(separator: ", ")) }
            ForEach(target.tools, id: \.self) { tool in
                let all = KeyGrantDraft.allTools
                let selected = allow[target.id, default: []].contains(tool)
                Toggle(tool == all ? "All tools on this server" : tool, isOn: Binding(get: { selected }, set: { on in
                    if tool == all {
                        allow[target.id] = on ? Set(target.tools) : []
                        if !on { ask[target.id] = [] }
                    } else if on {
                        allow[target.id, default: []].insert(tool)
                    } else {
                        allow[target.id]?.remove(tool)
                        allow[target.id]?.remove(all)
                        ask[target.id]?.remove(tool)
                        ask[target.id]?.remove(all)
                    }
                }))
                if grant.changed[target.id]?.contains(tool) == true {
                    Text("Definition changed. Review before allowing.").font(.footnote)
                }
                if selected && grant.approval {
                    Toggle("Ask before use", isOn: Binding(get: { ask[target.id, default: []].contains(tool) }, set: {
                        ask[target.id] = ScheduleAuthorization.approvals(
                            ask[target.id, default: []], allowed: allow[target.id, default: []],
                            tool: tool, enabled: $0)
                    }))
                }
            }
        }
    }

    private func load() async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        do {
            switch target {
            case let .subscription(parent, id):
                let request: APIRequest<ScheduleGrant> = try ChannelAPI.request(["agents", "events", "subscriptions", id, "grant"])
                grant = try await parent.repository.readEvents(request, in: parent.context)
            case let .schedule(parent, original, draft):
                let request: APIRequest<ScheduleGrant>
                if let original, apply == nil {
                    request = ScheduleAuthorization.status(original.id)
                } else {
                    request = try ScheduleAuthorization.offer(original: original, draft: draft)
                }
                grant = try await parent.repository.schedules(request, in: parent.context)
            }
            failed = false
        } catch {
            if error.isUnauthorized { await unauthorized() }
            failed = true
        }
    }

    private func write(revoking: Bool) async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        do {
            if case let .subscription(parent, id) = target {
                let body: [String: JSONValue]
                if revoking, let revision = grant?.revision {
                    body = ["expectedRevision": .string(revision)]
                } else if !revoking, canGrant, let eventFields { body = eventFields }
                else { return }
                let request: APIRequest<EmptyResponse> = try ChannelAPI.request(
                    ["agents", "events", "subscriptions", id, "grant"],
                    method: revoking ? .delete : .post, fields: body)
                try await parent.repository.changeEvent(request, context: parent.context)
            } else if case let .schedule(parent, original, _) = target, revoking, let original, let revision = grant?.revision {
                _ = try await parent.repository.schedules(
                    ScheduleAuthorization.revoke(original.id, revision: revision), in: parent.context)
            } else if case let .schedule(parent, _, _) = target, !revoking, let choice {
                if let apply { apply(choice) }
                else { _ = try await parent.repository.schedules(choice.confirm(), in: parent.context) }
            } else { return }
            dismiss()
        } catch {
            tools.removeAll()
            allow.removeAll()
            ask.removeAll()
            everything = false
            grant = nil
            failed = true
            if error.isUnauthorized { await unauthorized() }
        }
    }
}

struct ScheduleWorkspaces: View {
    let parent: SchedulesView
    @Binding var draft: ScheduleDraft
    @State private var machines: [CodeWorkspaceEnvironmentResult]?
    @State private var failed = false

    var body: some View {
        List {
            if let roots = draft.workspaces {
                Section("Selected workspaces") {
                    ForEach(roots, id: \.environmentId) { root in
                        Text("\(root.environmentId) · \(root.workspaceId)")
                        ForEach(root.additionalWorkspaceIds ?? [], id: \.self) { Text($0) }
                    }
                    Button("Clear workspaces", role: .destructive) { draft.workspaces = nil }
                }
            }
            if failed {
                Button("Couldn’t load workspaces. Try again") { Task { await load() } }
            } else if let machines {
                if machines.isEmpty { Text("No attached machines for this agent.") }
                ForEach(machines) { machine in
                    Section(machine.environment.name ?? machine.id) {
                        if machine.workspaces.isEmpty { Text("No workspaces available.") }
                        ForEach(machine.workspaces) { root in
                            Button {
                                draft.selectWorkspace(environment: machine.id, root: root.id, owners: machine.selectionOwners)
                            } label: {
                                VStack(alignment: .leading) {
                                    Text(root.displayName)
                                    if let repo = root.environment?.repo { Text(repo).font(.footnote) }
                                }
                            }
                        }
                    }
                }
            } else { ProgressView("Loading workspaces") }
        }
        .navigationTitle("Code workspaces")
        .task { await load() }
    }

    private func load() async {
        failed = false
        let chat = LibreChatDomain.Conversation(id: ConversationID(localDraftID: UUID()), title: "",
            target: ConversationTarget(endpoint: "agents", agentID: draft.agent))
        guard var inputs = await parent.repository.codeComposerContext(for: chat, addedAgentID: nil)?.workspace else {
            failed = true
            return
        }
        do {
            for machine in CodeWorkspaceRules.derive(inputs).environments {
                let status = try await parent.repository.schedules(
                    LibreChatCodeEnvironmentsAPI.status(id: machine.id), in: parent.context)
                inputs.statuses[machine.id] = CodeEnvironmentStatusSnapshot(status: status)
            }
            machines = CodeWorkspaceRules.derive(inputs).environments
        } catch {
            failed = true
            if error.isUnauthorized { await parent.onUnauthorized() }
        }
    }
}
