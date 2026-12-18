import LibreChatProtocol
import SwiftUI

struct SubagentGraphsSection: View {
    @Binding var settings: AgentOrchestration.Subagents
    let config: AgentOrchestrationConfig
    let agents: [AgentReference]
    let showSharing: Bool

    private struct Draft: Identifiable {
        let id = UUID()
        let index: Int?
        let graph: SubagentGraph
    }

    @State private var draft: Draft?

    var body: some View {
        Section {
            if !settings.graphs.isEmpty {
                Toggle("Enable graph teams", isOn: Binding(
                    get: { settings.graphsActive(in: config) },
                    set: { settings.setGraphs(settings.graphs, active: $0) }
                ))
            }
            if config.fileSharingEnabled && showSharing {
                Toggle("Share files with subagents", isOn: Binding(
                    get: { settings.shareFiles }, set: { settings.setShareFiles($0) }
                ))
            }
            ForEach(Array(settings.graphs.enumerated()), id: \.offset) { index, value in
                if let graph = SubagentGraph(value) {
                    Button {
                        draft = Draft(index: index, graph: graph)
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(graph.name)
                            Text(graph.detail).foregroundStyle(.secondary).font(.subheadline)
                            Text("\(name(graph.entry)) → \(name(graph.result))")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .swipeActions {
                        Button("Remove", role: .destructive) { remove(index) }
                    }
                    .accessibilityAction(named: "Remove \(graph.name)") { remove(index) }
                } else {
                    Text("This team uses an unsupported format. Its settings will be preserved.")
                }
            }
            if settings.graphCount < config.maxSubagents {
                Button("Add graph team", systemImage: "plus.circle") {
                    draft = Draft(index: nil, graph: SubagentGraph())
                }
            }
        } header: {
            Text("Subagent graphs (\(settings.graphCount)/\(config.maxSubagents))")
        } footer: {
            Text("A team runs a fixed sequence or parallel branches and returns one result. Graph teams don’t support tool approval. File sharing applies to all subagents.")
        }
        .sheet(item: $draft) { item in
            GraphEditor(graph: item.graph, agents: agents) { graph in
                var next = settings
                var teams = next.graphs
                if let index = item.index {
                    teams[index] = graph.payload
                } else {
                    teams.append(graph.payload)
                }
                next.setGraphs(teams, active: item.index == nil ? true : nil)
                if let issue = next.rosterIssue(limit: config.maxSubagents) { return issue }
                settings = next
                return nil
            }
        }
    }

    private func name(_ id: String) -> String {
        agents.first { $0.id == id }?.name ?? id
    }

    private func remove(_ index: Int) {
        var graphs = settings.graphs
        guard graphs.indices.contains(index) else { return }
        graphs.remove(at: index)
        settings.setGraphs(graphs, active: graphs.isEmpty ? false : nil)
    }
}

struct GraphEditor: View {
    @State var graph: SubagentGraph
    let agents: [AgentReference]
    let commit: (SubagentGraph) -> String?
    @Environment(\.dismiss) private var dismiss
    @State private var issue: String?

    var body: some View {
        NavigationStack {
            Form {
                Section("Team") {
                    TextField("Name", text: $graph.name)
                    TextField("Unique type", text: $graph.type)
                        .autocorrectionDisabled().textInputAutocapitalization(.never)
                    TextField("When to use this team", text: $graph.detail, axis: .vertical)
                        .lineLimit(2...6)
                }
                members
                if !graph.members.isEmpty {
                    Section {
                        memberPicker("Entry", selection: $graph.entry)
                        memberPicker("Result", selection: $graph.result)
                    }
                    connections
                }
            }
            .navigationTitle("Graph team")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        issue = graph.validationIssue ?? commit(graph)
                        if issue == nil { dismiss() }
                    }
                }
            }
            .alert("Check graph team", isPresented: Binding(
                get: { issue != nil }, set: { if !$0 { issue = nil } }
            )) {
                Button("OK") { issue = nil }
            } message: { Text(issue ?? "") }
        }
        .interactiveDismissDisabled()
    }

    private var members: some View {
        let options = agents.filter { !graph.members.contains($0.id) }
        return Section {
            ForEach(graph.members, id: \.self) { id in
                HStack {
                    Text(name(id))
                    Spacer()
                    Button("Remove", systemImage: "minus.circle", role: .destructive) { graph.remove(id) }
                        .buttonStyle(.borderless)
                        .labelStyle(.iconOnly)
                        .accessibilityLabel("Remove \(name(id))")
                }
            }
            if graph.members.count < SubagentGraph.memberLimit {
                Menu("Add member", systemImage: "person.badge.plus") {
                    ForEach(options) { agent in
                        Button(agent.name) { graph.add(agent.id) }
                    }
                }
                .disabled(options.isEmpty)
            }
        } header: {
            Text("Members (\(graph.members.count)/\(SubagentGraph.memberLimit))")
        } footer: {
            Text("Removing a member also removes its connections.")
        }
    }

    private func memberPicker(_ title: String, selection: Binding<String>) -> some View {
        AgentSelectionMenu(title: title, selection: selection,
                           options: graph.members.map { AgentReference(id: $0, name: name($0)) })
    }

    private var connections: some View {
        Section {
            ForEach($graph.edges) { $edge in
                NavigationLink {
                    edgeEditor($edge)
                } label: {
                    VStack(alignment: .leading) {
                        Text(summary(edge.from) + " → " + summary(edge.to))
                        if !edge.prompt.isEmpty {
                            Text(edge.prompt).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .onDelete { graph.edges.remove(atOffsets: $0) }
            if graph.members.count > 1 {
                Button("Add connection", systemImage: "plus.circle") {
                    graph.edges.append(.init())
                }
            }
        } header: {
            Text("Connections")
        } footer: {
            Text("Select a connection to choose its members. Use one connection with multiple sources to join parallel branches.")
        }
    }

    private func edgeEditor(_ edge: Binding<SubagentGraph.Edge>) -> some View {
        Form {
            endpoints("From", selection: edge.from)
            endpoints("To", selection: edge.to)
            Section {
                TextField("Optional instructions", text: edge.prompt, axis: .vertical).lineLimit(2...8)
                if !edge.wrappedValue.prompt.isEmpty {
                    Toggle("Exclude previous results", isOn: edge.excludeResults)
                }
            } footer: {
                Text("Instructions require a single destination. In a branched team, that destination must be the result.")
            }
        }
        .navigationTitle("Connection")
        .onChange(of: edge.wrappedValue.prompt) { _, value in
            if value.isEmpty { edge.wrappedValue.excludeResults = false }
        }
    }

    private func endpoints(_ title: String, selection: Binding<[String]>) -> some View {
        Section(title) {
            ForEach(graph.members, id: \.self) { id in
                Toggle(name(id), isOn: Binding(
                    get: { selection.wrappedValue.contains(id) },
                    set: { enabled in
                        selection.wrappedValue.removeAll { $0 == id }
                        if enabled { selection.wrappedValue.append(id) }
                    }
                ))
            }
        }
    }

    private func name(_ id: String) -> String {
        agents.first { $0.id == id }?.name ?? id
    }

    private func summary(_ ids: [String]) -> String {
        ids.isEmpty ? "Choose members" : ids.map(name).joined(separator: ", ")
    }
}

/// Keep the entire selected name visible, even when two agents share a prefix.
struct AgentSelectionMenu: View {
    let title: String
    @Binding var selection: String
    let options: [AgentReference]

    var body: some View {
        Menu {
            Picker(title, selection: $selection) {
                ForEach(options) { agent in
                    Text(agent.name).tag(agent.id)
                }
            }
        } label: {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text(title).foregroundStyle(.primary)
                    Text(options.first { $0.id == selection }?.name ?? selection)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                Image(systemName: "chevron.up.chevron.down")
                    .font(.caption)
                    .accessibilityHidden(true)
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
