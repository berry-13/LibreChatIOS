import LibreChatDomain
import LibreChatProtocol
import SwiftUI

struct ScheduleAccess: View {
    let parent: SchedulesView
    let original: ScheduleDTO?
    let draft: ScheduleDraft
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
        guard let grant else { return nil }
        return try? ScheduleAuthorization(grant: grant, original: original, draft: draft,
                                          hours: hours, tools: tools, allow: allow, ask: ask, everything: everything)
    }

    var body: some View {
        Form {
            if failed {
                Text("Couldn’t verify access. Reload the current offer before trying again.")
                Button("Reload") { Task { await load() } }
            } else if let grant {
                Section("Access") {
                    Text(grant.state.capitalized)
                    if let expiry = grant.expiresAtMs {
                        Text(Date(timeIntervalSince1970: expiry / 1000).formatted())
                    }
                    if grant.everything { Text("All current and future tools") }
                    ForEach(grant.allowed.keys.sorted(), id: \.self) { server in
                        Text("\(server) · \(grant.allowed[server, default: []].joined(separator: ", "))")
                    }
                    if !grant.tools.allowed.isEmpty { Text(grant.tools.allowed.joined(separator: ", ")) }
                    if apply == nil && grant.revision != nil && grant.state != "revoked" {
                        Button("Revoke access", role: .destructive) { revoke = true }
                    }
                }
                if let offer = grant.offer, offer.maxLifetimeHours > 0 {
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
                        Text("Choose 1 to \(min(8760, offer.maxLifetimeHours)) hours. Saving replaces the current grant. Unselected tools won’t run.")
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
                        if draft.workspaces != nil && !tools.contains("execute_code") {
                            Text("Allow execute_code to use the selected workspace.")
                        }
                    }
                    Button(apply == nil ? "Grant access" : "Use these permissions") { confirm = true }
                        .disabled(choice == nil)
                } else {
                    Text("No tools are available to authorize.")
                }
            } else {
                ProgressView("Loading access")
            }
        }
        .navigationTitle("Background access")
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
                        if $0 { ask[target.id, default: []].insert(tool) } else { ask[target.id]?.remove(tool) }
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
            let request: APIRequest<ScheduleGrant>
            if let original, apply == nil {
                request = ScheduleAuthorization.status(original.id)
            } else {
                request = try ScheduleAuthorization.offer(original: original, draft: draft)
            }
            grant = try await parent.repository.schedules(request, in: parent.context)
            failed = false
        } catch {
            if error.isUnauthorized { await parent.onUnauthorized() }
            failed = true
        }
    }

    private func write(revoking: Bool) async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        do {
            if revoking, let original, let revision = grant?.revision {
                _ = try await parent.repository.schedules(
                    ScheduleAuthorization.revoke(original.id, revision: revision), in: parent.context)
            } else if !revoking, let choice {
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
            if error.isUnauthorized { await parent.onUnauthorized() }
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
                                var choices = draft.workspaces ?? []
                                let previous = choices.first { $0.environmentId == machine.id }
                                choices.removeAll { $0.environmentId == machine.id }
                                choices.append(CodeWorkspaceSelection(environmentId: machine.id, workspaceId: root.id,
                                    agentIds: previous?.agentIds ?? machine.selectionOwners))
                                draft.workspaces = choices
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
