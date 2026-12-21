import LibreChatDomain
import LibreChatProtocol
import SwiftUI

struct ScheduleEditor: View {
    let parent: SchedulesView
    let original: ScheduleDTO?
    let saved: (ScheduleDTO) -> Void
    private let initial: ScheduleDraft
    @Environment(\.dismiss) private var dismiss
    @State private var draft: ScheduleDraft
    @State private var requestID = UUID()
    @State private var saving = false
    @State private var discard = false
    @State private var confirmGrant = false
    @State private var ambiguous = false
    @State private var conflict = false
    @State private var failure: String?
    @State private var chatTitle = ""
    @State private var agents: [ChatAgentSummary] = []
    @State private var projects: [ChatProject] = []
    @State private var agentError = false
    @State private var projectError = false
    @State private var fetching = true

    init(parent: SchedulesView, original: ScheduleDTO?, saved: @escaping (ScheduleDTO) -> Void) {
        self.parent = parent
        self.original = original
        self.saved = saved
        initial = ScheduleDraft(original, limits: parent.limits)
        _draft = State(initialValue: initial)
    }

    private var fixed: Bool { original?.target == "fixed" }
    private var pinned: Bool { parent.limits?.projectId != nil }
    private var problem: String? { draft.problem(original: original, limits: parent.limits) }

    var body: some View {
        NavigationStack {
            Form {
                if let failure {
                    Section {
                        Text(failure).foregroundStyle(.red)
                        if ambiguous {
                            Button("Retry same request") { Task { await save() } }
                                .disabled(saving)
                        }
                    }
                }
                Group {
                    Section {
                        TextField("Name", text: $draft.name, axis: .vertical)
                        Toggle("Enabled", isOn: $draft.enabled)
                        if fetching { ProgressView("Loading choices") }
                        agentPicker
                    }
                    timing
                    instructions
                    Section {
                        NavigationLink {
                            ScheduleFiles(parent: parent, selection: $draft.files)
                        } label: {
                            LabeledContent("Files", value: String(draft.files.count))
                        }
                    }
                    if original == nil && parent.limits?.fixed == true {
                        Section {
                            NavigationLink {
                                ScheduleDestination(parent: parent, draft: $draft, title: $chatTitle)
                            } label: {
                                VStack(alignment: .leading) {
                                    Text("Chat destination")
                                    Text(draft.chat.isEmpty ? "New chat on every run" : chatTitle)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .disabled(draft.agent.isEmpty)
                        } footer: {
                            Text("Choose a chat with a previous reply for this agent and project. The destination cannot change after saving.")
                        }
                    }
                    if parent.canUseProjects || pinned || parent.limits?.requireProject == true {
                        destination
                    }
                    Section {
                        Toggle("Require all MCP servers", isOn: $draft.strict)
                        if parent.limits?.mcpConsent == true {
                            if parent.limits?.codeWorkspaces == true {
                                NavigationLink("Code workspaces") {
                                    ScheduleWorkspaces(parent: parent, draft: $draft)
                                }
                                .disabled(draft.agent.isEmpty)
                            }
                            NavigationLink {
                                ScheduleAccess(parent: parent, original: original, draft: draft) { grant in
                                    draft.authorization = grant
                                }
                            } label: {
                                Label(draft.authorization == nil ? "Background access" : "Permissions selected",
                                      systemImage: draft.authorization == nil ? "key" : "checkmark.circle")
                            }
                            .disabled(draft.agent.isEmpty)
                            if draft.authorization != nil {
                                Button("Clear proposed permissions") { draft.authorization = nil }
                            }
                        }
                    } footer: {
                        Text("Skip the run if any MCP server needs sign-in, is unavailable or isn’t configured. When off, the agent runs without those servers.")
                    }
                }
                .disabled(saving || ambiguous || conflict)
                if let problem, draft != initial {
                    Text(problem).foregroundStyle(.secondary)
                }
            }
            .navigationTitle(original == nil ? "New schedule" : "Edit schedule")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        if draft == initial { dismiss() } else { discard = true }
                    }
                    .disabled(saving)
                }
                ToolbarItem(placement: .confirmationAction) {
                    if saving {
                        ProgressView()
                    } else {
                        Button("Save") {
                            if original?.hasMCPConsent == true && draft.authorization == nil { confirmGrant = true }
                            else { Task { await save() } }
                        }
                        .disabled(problem != nil || draft == initial || conflict || ambiguous)
                    }
                }
            }
            .confirmationDialog("Discard changes?", isPresented: $discard, titleVisibility: .visible) {
                Button("Discard changes", role: .destructive) { dismiss() }
            } message: {
                if ambiguous { Text("Check your schedules before creating another one. This request may have succeeded.") }
            }
            .confirmationDialog("Save without renewing tool access?", isPresented: $confirmGrant, titleVisibility: .visible) {
                Button("Save changes") { Task { await save() } }
            } message: {
                Text("Editing may end this schedule’s existing grant. Review background access before the next run.")
            }
            .onChange(of: draft.agent) { _, _ in
                draft.workspaces = nil
                draft.authorization = nil
            }
            .onChange(of: draft.workspaces) { _, _ in draft.authorization = nil }
            .interactiveDismissDisabled(saving || draft != initial)
            .task { await loadChoices() }
        }
    }

    @ViewBuilder private var agentPicker: some View {
        let selected = agents.first { $0.id.rawValue == draft.agent }
        NavigationLink {
            ScheduleChoices(title: "Select agent", values: agents.map { ($0.id.rawValue, $0.name) },
                            selection: $draft.agent, agents: agents)
        } label: {
            if let selected {
                HStack {
                    AgentAvatarIcon(agent: selected)
                    Text(selected.name)
                }
            } else {
                Text(draft.agent.isEmpty ? "Select agent" : draft.agent)
            }
        }
        .disabled(fixed || fetching || agents.isEmpty)
        if agentError { retry("Couldn’t load agents.") }
        else if !fetching && agents.isEmpty { Text("No agents available.").foregroundStyle(.secondary) }
    }

    private var instructions: some View {
        Section {
            TextField("Prompt", text: $draft.prompt, axis: .vertical)
                .lineLimit(4...12)
        } header: {
            HStack {
                Text("Prompt")
                Spacer()
                if parent.limits?.placeholders == true {
                    Menu("Insert field", systemImage: "plus.circle") {
                        Button("Date") { draft.prompt += "{{date}}" }
                        Button("Time") { draft.prompt += "{{time}}" }
                        Button("Weekday") { draft.prompt += "{{weekday}}" }
                        Button("Schedule name") { draft.prompt += "{{schedule}}" }
                    }
                    .textCase(nil)
                    .accessibilityHint("Adds a field at the end of the prompt.")
                }
            }
        }
    }

    private var destination: some View {
        Section {
            let name = projects.first(where: { $0.id.rawValue == draft.project })?.name
            NavigationLink {
                ScheduleChoices(title: "Project for results", values: projects.map { ($0.id.rawValue, $0.name) },
                                selection: $draft.project, allowEmpty: parent.limits?.requireProject != true)
            } label: {
                Label(name ?? projectFallback, systemImage: "folder")
            }
            .disabled(!parent.canUseProjects || pinned || fixed || fetching || (projects.isEmpty && draft.project.isEmpty))
            if projectError { retry("Couldn’t load projects.") }
            else if !fetching && projects.isEmpty && parent.limits?.requireProject == true && draft.project.isEmpty {
                Text("Create a project before saving this schedule.")
            }
        } header: {
            Text("Project for results")
        } footer: {
            if fixed || !draft.chat.isEmpty { Text("Uses a fixed existing chat.") }
        }
    }

    private var projectFallback: String {
        if !draft.project.isEmpty { return draft.project }
        return parent.limits?.requireProject == true ? "Select project" : "No project"
    }

    private func retry(_ label: String) -> some View {
        Button(label + " Try again") { Task { await loadChoices() } }.disabled(fetching)
    }

    private var timing: some View {
        Section("Timing") {
            Picker("Frequency", selection: $draft.frequency) {
                Text("Hourly").tag("hourly")
                Text("Daily").tag("daily")
                Text("Weekdays").tag("weekdays")
                Text("Weekly").tag("weekly")
                Text("Cron").tag("cron")
            }
            if draft.frequency == "cron" {
                TextField("Cron expression", text: $draft.cron)
                    .autocorrectionDisabled().textInputAutocapitalization(.never)
            } else if draft.frequency == "hourly" {
                Picker("Minute", selection: $draft.minute) {
                    ForEach(0..<60, id: \.self) { Text(String(format: "%02d", $0)).tag($0) }
                }
            } else {
                DatePicker("Time", selection: clock, displayedComponents: .hourAndMinute)
                    .environment(\.timeZone, TimeZone.gmt)
                if draft.frequency == "weekly" {
                    ForEach(0..<7, id: \.self) { offset in
                        let day = (Calendar.current.firstWeekday - 1 + offset) % 7
                        Button {
                            if !draft.days.insert(day).inserted { draft.days.remove(day) }
                        } label: {
                            HStack {
                                Text(Calendar.current.weekdaySymbols[day])
                                Spacer()
                                if draft.days.contains(day) { Image(systemName: "checkmark") }
                            }
                        }
                        .accessibilityAddTraits(draft.days.contains(day) ? .isSelected : [])
                    }
                }
            }
            NavigationLink {
                ScheduleChoices(title: "Time zone", values: zones.map { ($0, $0) }, selection: $draft.zone)
            } label: {
                LabeledContent("Time zone", value: draft.zone)
            }
            if let floor = parent.limits?.minIntervalMinutes, floor > 0 {
                Text("Minimum interval of \(floor) minutes").font(.footnote).foregroundStyle(.secondary)
            }
        }
    }

    private var zones: [String] {
        Set(TimeZone.knownTimeZoneIdentifiers + ["UTC", draft.zone]).sorted()
    }

    // Treat the picker's hour and minute as wall time. A fixed UTC date keeps
    // the device's DST transition from silently moving a selected hour.
    private var clock: Binding<Date> {
        Binding {
            Date(timeIntervalSinceReferenceDate: Double(draft.hour * 3600 + draft.minute * 60))
        } set: { value in
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = .gmt
            draft.hour = calendar.component(.hour, from: value)
            draft.minute = calendar.component(.minute, from: value)
        }
    }

    private func loadChoices() async {
        fetching = true
        defer { fetching = false }
        do {
            var cursor: String?
            var seen = Set<String>()
            var values: [ChatAgentSummary] = []
            repeat {
                let page = try await parent.repository.scheduleAgents(parent.context, cursor: cursor)
                values += page.agents
                cursor = page.nextCursor
            } while cursor.map({ seen.insert($0).inserted }) == true
            agents = values
            agentError = false
        } catch {
            if error.isUnauthorized { await parent.onUnauthorized(); return }
            agentError = true
        }
        guard parent.canUseProjects else { return }
        do {
            var cursor: String?
            var seen = Set<String>()
            var values: [ChatProject] = []
            repeat {
                let page = try await parent.repository.scheduleProjects(parent.context, cursor: cursor)
                values += page.projects
                cursor = page.nextCursor
            } while cursor.map({ seen.insert($0).inserted }) == true
            projects = values
            projectError = false
        } catch {
            if error.isUnauthorized { await parent.onUnauthorized(); return }
            projectError = true
        }
    }

    private func save() async {
        guard !saving, !conflict, problem == nil else { return }
        saving = true
        defer { saving = false }
        do {
            let request = try draft.request(original: original, limits: parent.limits, requestID: requestID)
            let result = try await parent.repository.schedules(request, in: parent.context)
            guard !result.id.isEmpty, original == nil || result.id == original?.id else {
                throw LibreChatProtocolError.invalidResponse
            }
            saved(result)
            dismiss()
        } catch {
            if error.isUnauthorized { await parent.onUnauthorized(); return }
            if case let LibreChatProtocolError.httpStatus(code, _, _) = error, (400..<500).contains(code), !ambiguous {
                if original != nil && (code == 409 || code == 404) {
                    conflict = true
                    failure = "This schedule changed or was removed. Close the editor and refresh before editing again."
                } else {
                    failure = "Couldn’t save. Check the agent, project, time and server limits."
                }
            } else if original == nil {
                ambiguous = true
                failure = "Couldn’t confirm creation. Retry the same request or close and check your schedules."
            } else {
                conflict = true
                failure = "Couldn’t confirm changes. Close and refresh to check the latest schedule."
            }
        }
    }
}

private struct ScheduleChoices: View {
    let title: String
    let values: [(String, String)]
    @Binding var selection: String
    var agents: [ChatAgentSummary] = []
    var allowEmpty = false
    @State private var search = ""
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        List {
            if allowEmpty && search.isEmpty { row("", "No project") }
            ForEach(values.indices, id: \.self) { index in
                let value = values[index]
                if search.isEmpty || value.1.localizedCaseInsensitiveContains(search) {
                    row(value.0, value.1)
                }
            }
        }
        .navigationTitle(title)
        .searchable(text: $search)
    }

    private func row(_ id: String, _ name: String) -> some View {
        Button {
            selection = id
            dismiss()
        } label: {
            HStack {
                if let agent = agents.first(where: { $0.id.rawValue == id }) {
                    AgentAvatarIcon(agent: agent)
                }
                Text(name)
                Spacer()
                if selection == id { Image(systemName: "checkmark") }
            }
        }
        .accessibilityAddTraits(selection == id ? .isSelected : [])
    }
}

private struct ScheduleDestination: View {
    let parent: SchedulesView
    @Binding var draft: ScheduleDraft
    @Binding var title: String
    @Environment(\.dismiss) private var dismiss
    @State private var rows: [(String, String)] = []
    @State private var next: String?
    @State private var loading = true
    @State private var failed = false

    var body: some View {
        List {
            choice("", "New chat on every run")
            ForEach(rows, id: \.0) { id, name in choice(id, name) }
            if loading { ProgressView("Loading chats") }
            else if failed { Button("Couldn’t load chats. Try again") { Task { await load() } } }
            else if next != nil { Button("Load more") { Task { await load() } } }
            else if rows.isEmpty { Text("No eligible chats for this agent and project.") }
        }
        .navigationTitle("Chat destination")
        .task { if rows.isEmpty { await load() } }
    }

    private func choice(_ id: String, _ name: String) -> some View {
        Button {
            draft.chat = id
            title = name
            dismiss()
        } label: {
            HStack {
                Text(name)
                Spacer()
                if draft.chat == id { Image(systemName: "checkmark") }
            }
        }
    }

    private func load() async {
        loading = true
        defer { loading = false }
        do {
            let page = try await parent.repository.schedules(
                ScheduleChatPage.page(project: draft.project, cursor: next), in: parent.context)
            var seen = Set(rows.map(\.0))
            rows += page.choices(agent: draft.agent, project: draft.project).filter { seen.insert($0.0).inserted }
            next = page.nextCursor == next ? nil : page.nextCursor
            failed = false
        } catch {
            if error.isUnauthorized { await parent.onUnauthorized() }
            failed = true
        }
    }
}

private struct ScheduleFiles: View {
    let parent: SchedulesView
    @Binding var selection: [String]
    @State private var items: [FileLibraryItem] = []
    @State private var loading = true
    @State private var failed = false
    @State private var search = ""

    var body: some View {
        List {
            Section {
                ForEach(selection, id: \.self) { id in
                    Button(role: .destructive) {
                        selection.removeAll { $0 == id }
                    } label: {
                        Label(items.first { $0.id == id }?.file.filename ?? id, systemImage: "minus.circle")
                    }
                    .accessibilityHint("Remove from this schedule")
                }
            } header: {
                Text("Selected (\(selection.count) of 10)")
            } footer: {
                Text("The server retains selected files for use on future runs.")
            }
            Section("File library") {
                if loading { ProgressView("Loading files") }
                else if failed { Button("Couldn’t load files. Try again") { Task { await load() } } }
                else if items.isEmpty { Text("No files in your library.") }
                ForEach(items.filter {
                    !selection.contains($0.id) && (search.isEmpty || $0.file.filename.localizedCaseInsensitiveContains(search))
                }) { item in
                    Button {
                        if selection.count < 10 && !selection.contains(item.id) { selection.append(item.id) }
                    } label: {
                        Label(item.file.filename, systemImage: "plus.circle")
                    }
                    .disabled(selection.count >= 10)
                }
            }
        }
        .navigationTitle("Files")
        .searchable(text: $search)
        .task { await load() }
    }

    private func load() async {
        loading = true
        defer { loading = false }
        do {
            let files = try await parent.repository.schedules(LibreChatFilesAPI.catalog(), in: parent.context)
            items = LibreChatFileCatalogMapper.snapshot(from: files).items
            failed = false
        } catch {
            if error.isUnauthorized { await parent.onUnauthorized() }
            failed = true
        }
    }
}
