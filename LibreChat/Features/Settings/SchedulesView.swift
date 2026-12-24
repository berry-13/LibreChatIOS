import LibreChatDomain
import LibreChatProtocol
import SwiftUI

struct SchedulesView: View {
    let repository: LibreChatRepository
    let context: ScheduleContext
    var canUseProjects = false
    let onUnauthorized: @MainActor () async -> Void
    let openConversation: ((LibreChatDomain.Conversation) -> Void)?

    @State private var creating = false
    @State private(set) var limits: ScheduleLimitsDTO?
    @State private var schedules: [ScheduleDTO]?
    @State private var loading = false
    @State private var failed = false

    var body: some View {
        List {
            NavigationLink {
                ScheduleActivityView(parent: self, names: names,
                    fixed: Set((schedules ?? []).filter { $0.target == "fixed" }.map(\.id)))
            } label: {
                Label("Run history", systemImage: "clock.arrow.circlepath")
            }
            if failed {
                Section {
                    Text("Couldn’t load schedules.")
                    Button("Try again") { Task { await load() } }
                }
            } else if let schedules {
                if context.canManage, let maximum = limits?.maxPerUser, schedules.count >= maximum {
                    Text("Schedule limit reached (\(maximum)).").foregroundStyle(.secondary)
                }
                if schedules.isEmpty {
                    ContentUnavailableView("No schedules", systemImage: "calendar",
                                           description: context.canManage ? Text("Use the plus button to schedule an agent.") : nil)
                } else {
                    Section("Schedules") {
                        ForEach(schedules) { schedule in
                            NavigationLink {
                                ScheduleDetail(parent: self, initial: schedule)
                            } label: {
                                VStack(alignment: .leading, spacing: 5) {
                                    Text(schedule.name).font(.headline)
                                    Text(schedule.recurrence).foregroundStyle(.secondary)
                                    if !(schedule.inFlight ?? []).isEmpty {
                                        Label("Running", systemImage: "play.circle")
                                    } else if !schedule.enabled {
                                        Label("Disabled", systemImage: "pause.circle")
                                    } else if let next = schedule.nextRunAt {
                                        Text("Next run \(automationDate(next, zone: schedule.timezone))")
                                    } else {
                                        Label("Enabled", systemImage: "checkmark.circle")
                                    }
                                }
                                .font(.subheadline)
                                .padding(.vertical, 4)
                            }
                            .accessibilityIdentifier("schedule-\(schedule.id)")
                        }
                    }
                }
            } else {
                ProgressView("Loading schedules")
            }
        }
        .navigationTitle("Schedules")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if context.canManage, let schedules, !failed {
                ToolbarItem(placement: .primaryAction) {
                    Button("New schedule", systemImage: "plus") { creating = true }
                        .disabled(loading || schedules.count >= (limits?.maxPerUser ?? Int.max))
                }
            }
        }
        .sheet(isPresented: $creating, onDismiss: { Task { await load() } }) {
            ScheduleEditor(parent: self, original: nil) { _ in }
        }
        .refreshable { await load() }
        .task { await load() }
    }

    private var names: [String: String] {
        Dictionary((schedules ?? []).map { ($0.id, $0.name) }, uniquingKeysWith: { _, latest in latest })
    }

    private func load() async {
        guard !loading else { return }
        loading = true
        defer { loading = false }
        do {
            let page = try await repository.schedules(LibreChatSchedulesAPI.list(), in: context)
            schedules = page.schedules
            limits = page.limits
            failed = false
        } catch {
            if error.isUnauthorized { await onUnauthorized() }
            else if !Task.isCancelled { failed = true }
        }
    }
}

private struct ScheduleDetail: View {
    let parent: SchedulesView
    let initial: ScheduleDTO
    @Environment(\.dismiss) private var dismiss
    @State private var editing = false
    @State private var current: ScheduleDTO?
    @State private var pending: Command?
    @State private var busy = false
    @State private var stale = false
    @State private var message: String?
    @State private var startedChat: String?

    private enum Command: String, Identifiable {
        case run = "Run now"
        case enable = "Turn on"
        case disable = "Turn off"
        case delete = "Delete schedule"
        var id: String { rawValue }

        var explanation: String {
            switch self {
            case .run: "This starts another run and may use credits. Check run history first if a previous request was interrupted."
            case .enable: "This agent will run automatically at the scheduled times."
            case .delete: "This stops future runs and requests cancellation of active runs. You can’t undo this."
            case .disable: "Future automatic runs will stop. A run already in progress can still finish."
            }
        }
    }

    private var schedule: ScheduleDTO { current ?? initial }

    var body: some View {
        List {
            Section {
                Text(schedule.name).font(.title2.bold())
                Label(schedule.enabled ? "Enabled" : "Disabled",
                      systemImage: schedule.enabled ? "checkmark.circle" : "pause.circle")
                if !schedule.enabled, let reason = schedule.disabledReason {
                    Text(readable(reason)).foregroundStyle(.secondary)
                }
                if let message { Text(message).foregroundStyle(.secondary) }
                if busy { ProgressView("Updating schedule") }
                if stale {
                    Button("Refresh schedule") { Task { await perform(nil) } }
                } else if parent.context.canManage {
                    if schedule.codeWorkspaces == nil || parent.limits?.mcpConsent == true {
                        Button("Edit schedule", systemImage: "pencil") { editing = true }
                    } else {
                        Text("Edit schedules with code workspaces on the web.").font(.footnote)
                    }
                    if parent.limits?.mcpConsent == true {
                        NavigationLink("Background access") {
                            ScheduleAccess(parent: parent, original: schedule,
                                           draft: ScheduleDraft(schedule, limits: parent.limits))
                                .onDisappear { Task { await perform(nil) } }
                        }
                    }
                    Button("Run now", systemImage: "play.circle") { pending = .run }
                        .disabled(!schedule.canRun)
                    Button(schedule.enabled ? "Turn off" : "Turn on",
                           systemImage: schedule.enabled ? "pause.fill" : "play.fill") {
                        pending = schedule.enabled ? .disable : .enable
                    }
                }
            }
            .disabled(busy)

            Section("Timing") {
                Text(schedule.recurrence)
                if schedule.enabled, let next = schedule.nextRunAt {
                    Text("Next run \(automationDate(next, zone: schedule.timezone))")
                }
            }
            Section("Instructions") {
                Text(schedule.prompt).textSelection(.enabled)
                Text("Agent \(schedule.agent_id)").font(.footnote).foregroundStyle(.secondary)
                if schedule.target == "fixed" {
                    Text("Continue in the same chat")
                    ScheduleChatButton(parent: parent, id: schedule.targetConversationId)
                } else {
                    Text("Start a new chat for each run")
                }
                if schedule.hasMCPConsent == true { Text("MCP access granted") }
                if schedule.mcpStrict == true { Text("Requires all MCP servers to be available") }
                if schedule.codeWorkspaces != nil { Text("Uses a code workspace") }
            }
            if !activeChats.isEmpty {
                Section("Started runs") {
                    ForEach(activeChats, id: \.self) { id in
                        ScheduleChatButton(parent: parent, id: id)
                    }
                }
            }
            Section("Activity") {
                if let last = schedule.lastRun {
                    Text(readable(last.status)).font(.headline)
                    Text(automationDate(last.firedAt, zone: schedule.timezone)).foregroundStyle(.secondary)
                    ScheduleChatButton(parent: parent, id: last.conversationId)
                }
                LabeledContent("Runs", value: String(schedule.runCount))
                LabeledContent("Failures", value: String(schedule.failureCount))
            }
            if parent.context.canManage && !stale {
                Section {
                    Button("Delete schedule", systemImage: "trash", role: .destructive) { pending = .delete }
                        .disabled(busy)
                }
            }
        }
        .sheet(isPresented: $editing) {
            ScheduleEditor(parent: parent, original: schedule) { updated in
                current = updated
                startedChat = nil
                message = "Changes saved."
                Task { await perform(nil) }
            }
        }
        .navigationTitle("Schedule")
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await perform(nil) }
        .confirmationDialog(schedule.name, isPresented: Binding(
            get: { pending != nil }, set: { if !$0 { pending = nil } }
        ), titleVisibility: .visible, presenting: pending) { command in
            Button(command == .run ? "Start run" : command.rawValue,
                   role: command == .delete ? .destructive : nil) { Task { await perform(command) } }
        } message: { command in
            Text(command.explanation)
        }
    }

    private var activeChats: [String] {
        let ids = (schedule.inFlight ?? []).map(\.conversationId)
        if let startedChat, !ids.contains(startedChat) { return [startedChat] + ids }
        return ids
    }

    private func perform(_ command: Command?) async {
        guard !busy, command == nil || (!stale && parent.context.canManage) else { return }
        busy = true
        message = nil
        defer { busy = false }
        do {
            switch command {
            case .delete:
                let result = try await parent.repository.schedules(
                    LibreChatSchedulesAPI.delete(schedule), in: parent.context)
                guard result.id == schedule.id else { throw LibreChatProtocolError.invalidResponse }
                dismiss()
                return
            case .run:
                startedChat = nil
                let response = try await parent.repository.schedules(
                    LibreChatSchedulesAPI.run(schedule), in: parent.context)
                guard response.scheduleId == initial.id, response.status == "started" else {
                    throw LibreChatProtocolError.invalidResponse
                }
                startedChat = response.conversationId
                message = "Run started."
            case .enable, .disable:
                let enabled = command == .enable
                let updated = try await parent.repository.schedules(
                    LibreChatSchedulesAPI.setEnabled(enabled, for: schedule), in: parent.context)
                guard updated.id == initial.id, updated.enabled == enabled else {
                    throw LibreChatProtocolError.invalidResponse
                }
                current = updated
            case nil:
                startedChat = nil
            }
            // Only the list carries in-flight chats, including simultaneous runs.
            let list = try await parent.repository.schedules(LibreChatSchedulesAPI.list(), in: parent.context)
            guard let fresh = list.schedules.first(where: { $0.id == initial.id }) else {
                stale = true
                message = "This schedule is no longer available."
                return
            }
            current = fresh
            stale = false
        } catch {
            stale = true
            if error.isUnauthorized { await parent.onUnauthorized() }
            else if command == .run {
                message = startedChat == nil
                    ? "Couldn’t confirm the run. Check run history before starting another."
                    : "Run started. Refresh to see the latest status."
            } else {
                message = "Couldn’t verify this schedule. Refresh to check for changes."
            }
        }
    }
}

private struct ScheduleActivityView: View {
    let parent: SchedulesView
    let names: [String: String]
    let fixed: Set<String>
    @State private var history: ScheduleActivityDTO?
    @State private var loading = false
    @State private var failure: String?
    @State private var retryCursor: String?

    var body: some View {
        List {
            if let history {
                if history.runs.isEmpty {
                    ContentUnavailableView("No runs yet", systemImage: "clock")
                }
                ForEach(history.runs) { run in
                    VStack(alignment: .leading, spacing: 5) {
                        Text(names[run.scheduleId] ?? "Schedule unavailable").font(.headline)
                        Text(readable(run.status))
                        Text(automationDate(run.firedAt ?? run.scheduledFor))
                            .font(.subheadline).foregroundStyle(.secondary)
                        if let duration = run.durationMs {
                            Text(Duration.milliseconds(duration).formatted(.units(allowed: [.hours, .minutes, .seconds])))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        if fixed.contains(run.scheduleId), run.conversationId != nil,
                           run.status == "started" || run.status == "requires_action" {
                            NavigationLink("Review live run") {
                                FixedRunReview(parent: parent, run: run)
                            }
                        } else {
                            ScheduleChatButton(parent: parent, id: run.conversationId)
                        }
                    }
                    .padding(.vertical, 4)
                }
            }
            if loading {
                ProgressView("Loading activity")
            } else if let failure {
                Text(failure)
                Button("Try again") { Task { await load(before: retryCursor) } }
            } else if let next = history?.next, !next.isEmpty {
                Button("Load earlier runs") { Task { await load(before: next) } }
            }
        }
        .navigationTitle("Run history")
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await load() }
        .task { await load() }
    }

    private func load(before: String? = nil) async {
        guard !loading else { return }
        loading = true
        failure = nil
        defer { loading = false }
        do {
            let page = try await parent.repository.schedules(
                LibreChatSchedulesAPI.activity(before: before), in: parent.context)
            history = before == nil ? page : history?.appending(page)
        } catch {
            if error.isUnauthorized { await parent.onUnauthorized() }
            else if !Task.isCancelled {
                retryCursor = before
                failure = "Couldn’t load run history."
            }
        }
    }
}

private struct ScheduleChatButton: View {
    let parent: SchedulesView
    let id: String?
    @State private var opening = false
    @State private var failed = false

    var body: some View {
        if let id, !id.isEmpty, let open = parent.openConversation {
            Button("Open chat", systemImage: "bubble.left") { opening = true }
                .buttonStyle(.borderless)
                .disabled(opening)
                .task(id: opening) {
                    guard opening else { return }
                    defer { opening = false }
                    failed = false
                    do {
                        let chat = try await parent.repository.scheduleChat(id, in: parent.context)
                        if !Task.isCancelled { open(chat) }
                    } catch {
                        if error.isUnauthorized { await parent.onUnauthorized() }
                        else if !Task.isCancelled { failed = true }
                    }
                }
            if failed { Text("Couldn’t open this chat.").font(.footnote) }
        }
    }
}

func automationDate(_ raw: String, zone: String? = nil) -> String {
    let parser = ISO8601DateFormatter()
    parser.formatOptions.insert(.withFractionalSeconds)
    guard let date = parser.date(from: raw) ?? ISO8601DateFormatter().date(from: raw) else { return raw }
    let formatter = DateFormatter()
    formatter.timeZone = zone.flatMap { TimeZone(identifier: $0) } ?? .current
    formatter.setLocalizedDateFormatFromTemplate("yMMMdjmz")
    return formatter.string(from: date)
}

private func readable(_ code: String) -> String {
    switch code {
    case "skipped_overlap": "Skipped because another run was active"
    case "skipped_balance": "Skipped due to insufficient balance"
    case "skipped_cap": "Skipped because the hourly limit was reached"
    case "requires_action": "Needs your attention"
    case "mcp_reauth_required": "Reconnect the MCP server on the web"
    case "mcp_configuration_missing": "MCP configuration missing"
    case "mcp_permission_denied": "MCP access denied"
    case "sign_in_required": "Sign in for background runs on the web"
    default: code.replacingOccurrences(of: "_", with: " ").capitalized
    }
}

private extension ScheduleDTO {
    var recurrence: String {
        if let cron = cadence.expression { return "Cron \(cron) · \(timezone)" }
        guard let minute = cadence.minute, let hour = cadence.hour else { return timezone }
        if cadence.frequency == "hourly" {
            return String(format: "Every hour at :%02d · %@", minute, timezone)
        }
        var label = readable(cadence.frequency)
        if cadence.frequency == "weekly" {
            let days = cadence.daysOfWeek ?? []
            let symbols = Calendar.current.weekdaySymbols
            label = (days.isEmpty ? [1] : days).compactMap {
                symbols.indices.contains($0) ? symbols[$0] : nil
            }.joined(separator: ", ")
        }
        return String(format: "%@ at %02d:%02d · %@", label, hour, minute, timezone)
    }
}

private struct FixedRunReview: View {
    let parent: SchedulesView
    let run: ScheduleRunDTO
    @State private var pause: FixedRunPause?
    @State private var text = ""
    @State private var status = "Checking run…"
    @State private var available = false
    @State private var submitting = false
    @State private var stopping = false
    @State private var stopRequested = false
    @State private var confirmStop = false
    @State private var operation = UUID()
    @State private var submission: Submission?

    private struct Submission {
        let pause: FixedRunPause
        let decisions: [ToolApprovalResolution]?
        let answer: String?
        let answers: [String: String]?
    }

    var body: some View {
        List {
            Section {
                Text(status)
                if !text.isEmpty { Text(text).textSelection(.enabled) }
                if let pause, let interaction = pause.interaction {
                    PendingInteractionView(interaction: interaction, isResponding: submitting) { decisions, answer, answers in
                        guard !submitting, !stopping else { return }
                        if decisions != nil || answer != nil || answers != nil {
                            submitting = true
                            submission = Submission(pause: pause, decisions: decisions, answer: answer, answers: answers)
                        }
                        operation = UUID()
                    }
                    .id(pause.actionId)
                    .disabled(stopping)
                }
                if available {
                    Button("Stop run", systemImage: "stop.circle", role: .destructive) { confirmStop = true }
                        .disabled(stopping || submitting)
                }
                Button("Check status") {
                    stopRequested = false
                    submission = nil
                    operation = UUID()
                }
                .disabled(stopping || submitting)
                ScheduleChatButton(parent: parent, id: run.conversationId)
            }
        }
        .navigationTitle("Live run")
        .task(id: operation) { await review(operation) }
        .confirmationDialog("Stop this run?", isPresented: $confirmStop, titleVisibility: .visible) {
            Button("Stop run", role: .destructive) { Task { await stop() } }
        }
    }

    private func review(_ id: UUID) async {
        let proposed = submission
        submission = nil
        pause = nil
        available = false
        status = "Checking run…"
        defer { if operation == id { submitting = false } }
        do {
            if proposed == nil {
                let current = try await parent.repository.fixedStatus(run, in: parent.context)
                guard current.conversationId == run.conversationId, operation == id else {
                    throw LibreChatProtocolError.invalidResponse
                }
                available = true
                if current.paused {
                    let action = try await parent.repository.fixedAction(run, in: parent.context)
                    guard action.conversationId == current.conversationId, action.interaction != nil,
                          operation == id else { throw LibreChatProtocolError.invalidResponse }
                    pause = action
                    status = "Waiting for your response"
                    return
                }
            }
            status = proposed == nil ? "Running" : "Resuming…"
            let interruption = try await parent.repository.followFixedRun(run, in: parent.context, pause: proposed?.pause,
                resolutions: proposed?.decisions, answer: proposed?.answer, answers: proposed?.answers) { output in
                guard operation == id else { return }
                text = output
                guard !stopRequested else { return }
                submitting = false
                available = true
                status = "Running"
            }
            guard operation == id else { return }
            if let interruption {
                guard !stopRequested else { return }
                pause = interruption
                available = true
                status = "Waiting for your response"
                return
            }
            available = false
            status = "Run ended. Open the chat for the saved result."
        } catch {
            guard operation == id, !Task.isCancelled, !stopRequested else { return }
            status = "Run status unavailable. Check again or open the chat."
            if error.isUnauthorized { await parent.onUnauthorized() }
        }
    }

    private func stop() async {
        guard available, !stopping, !submitting else { return }
        stopping = true
        defer { stopping = false }
        do {
            try await parent.repository.stopFixedRun(run, in: parent.context)
            stopRequested = true
            available = false
            pause = nil
            status = "Stop requested."
        } catch {
            status = "Couldn’t confirm the stop. Check status before trying again."
            if error.isUnauthorized { await parent.onUnauthorized() }
        }
    }
}
