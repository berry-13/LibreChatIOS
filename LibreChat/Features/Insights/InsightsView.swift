import LibreChatDomain
import LibreChatProtocol
import SwiftUI

/// Insights, as the web's dashboard reads on a phone: the headline numbers,
/// activity against the previous period, the usage cards for the scope at
/// hand, people, and the period's conversations.
struct InsightsView: View {
    @State private var model: InsightsScreenModel
    @State private var isChoosingDates = false

    init(repository: LibreChatRepository, onUnauthorized: @escaping @MainActor () async -> Void) {
        _model = State(initialValue: InsightsScreenModel(repository: repository, onUnauthorized: onUnauthorized))
    }

    var body: some View {
        content
            .background(Color(uiColor: .systemGroupedBackground))
            .navigationTitle("Insights")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if model.report != nil {
                    ToolbarItemGroup(placement: .topBarTrailing) {
                        scopeMenu
                        periodMenu
                    }
                }
            }
            .sheet(isPresented: $isChoosingDates) {
                InsightsDateRangeSheet(initial: model.filters.custom) { window in
                    model.filters.custom = window
                }
            }
            .task { await model.loadAccess() }
            .task(id: ReportKey(access: model.access, filters: model.filters)) {
                await model.loadReport()
            }
    }

    private struct ReportKey: Hashable {
        let access: InsightsScreenModel.Access
        let filters: InsightsFilters
    }

    @ViewBuilder
    private var content: some View {
        switch model.access {
        case .loading:
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        case let .failed(message):
            retry(message) { Task { await model.loadAccess() } }
        case .denied:
            ContentUnavailableView(
                "Insights are not available",
                systemImage: "lock",
                description: Text("Ask an administrator for access to insights for your agents.")
            )
        case .granted:
            if let report = model.report {
                if report.isEmpty {
                    VStack(spacing: 12) {
                        refreshError
                        ContentUnavailableView(
                            "No activity in this period",
                            systemImage: "chart.bar",
                            description: Text("Try a longer period or a different scope.")
                        )
                    }
                } else {
                    dashboard(report)
                }
            } else if let error = model.reportError {
                retry(error) { Task { await model.loadReport() } }
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    private func dashboard(_ report: InsightsReport) -> some View {
        ScrollView {
            VStack(spacing: 12) {
                refreshError
                InsightsTiles(report: report)
                InsightsActivity(report: report)
                InsightsModels(report: report)
                // One agent needs no agent ranking, and only the whole
                // deployment has endpoints to compare.
                if !model.isSingleAgent {
                    InsightsAgents(report: report)
                }
                if report.scope == .all {
                    InsightsEndpoints(report: report)
                }
                InsightsRhythm(report: report)
                InsightsQualityCard(report: report)
                InsightsPeople(report: report)
                NavigationLink {
                    InsightsConversationsView(model: model)
                } label: {
                    HStack {
                        Label("Latest conversations", systemImage: "bubble.left.and.bubble.right")
                        Spacer()
                        Text(InsightsNumbers.exact(Double(report.summary.totalConversations)))
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                        Image(systemName: "chevron.right")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(.tertiary)
                    }
                    .padding()
                    .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
                }
                .buttonStyle(.plain)
            }
            .padding()
            // While a new period or scope loads, the last one recedes so it is
            // never read as the answer to the new choice.
            .opacity(model.isLoadingReport ? 0.5 : 1)
            .animation(.easeInOut(duration: 0.2), value: model.isLoadingReport)
        }
        .refreshable { await model.loadReport() }
    }

    /// A failed refresh keeps the last figures, and says so above them.
    @ViewBuilder
    private var refreshError: some View {
        if model.reportError != nil, model.report != nil, !model.isLoadingReport {
            HStack {
                Text("These figures could not be refreshed, so they may be out of date.")
                    .font(.footnote)
                Spacer()
                Button("Try again") { Task { await model.loadReport() } }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
            }
            .padding(12)
            .background(Color.red.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
        }
    }

    private func retry(_ message: String, action: @escaping () -> Void) -> some View {
        ContentUnavailableView {
            Label(message, systemImage: "exclamationmark.triangle")
        } actions: {
            Button("Try again", action: action).buttonStyle(.bordered)
        }
    }

    private var periodMenu: some View {
        Menu {
            Picker("Period", selection: Binding(
                get: { model.filters.custom == nil ? model.filters.period : nil },
                set: { period in
                    guard let period else { return }
                    model.filters.custom = nil
                    model.filters.period = period
                }
            )) {
                Text("Last 24 hours").tag(InsightsPeriod?.some(.day))
                Text("Last 7 days").tag(InsightsPeriod?.some(.week))
                Text("Last 30 days").tag(InsightsPeriod?.some(.month))
            }
            Button("Choose dates", systemImage: "calendar") { isChoosingDates = true }
        } label: {
            Label("Period", systemImage: "calendar")
        }
    }

    private var scopeMenu: some View {
        let agents = model.report?.agents ?? []
        return Menu {
            Picker("Scope", selection: Binding(
                get: { model.resolvedScope },
                set: { model.filters.scope = $0 }
            )) {
                if model.scopes.contains(.all) {
                    Text("All activity").tag(InsightsScopeChoice.scope(.all))
                }
                Text(agents.count == 1 ? "1 agent" : "All \(agents.count) agents").tag(InsightsScopeChoice.scope(.agents))
                ForEach(agents) { agent in
                    Text(agent.name).tag(InsightsScopeChoice.agent(agent.id))
                }
            }
        } label: {
            Label("Scope", systemImage: "line.3.horizontal.decrease.circle")
        }
    }
}

/// A custom window of up to 30 days, as the web's date picker allows.
private struct InsightsDateRangeSheet: View {
    let apply: (DateInterval) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var start: Date
    @State private var end: Date

    init(initial: DateInterval?, apply: @escaping (DateInterval) -> Void) {
        self.apply = apply
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        _start = State(initialValue: initial?.start ?? calendar.date(byAdding: .day, value: -6, to: today) ?? today)
        _end = State(initialValue: initial.map { calendar.date(byAdding: .second, value: -1, to: $0.end) ?? $0.end } ?? today)
    }

    var body: some View {
        let calendar = Calendar.current
        let latestEnd = min(Date(), calendar.date(byAdding: .day, value: 29, to: start) ?? start)
        NavigationStack {
            Form {
                DatePicker("Start", selection: $start, in: ...Date(), displayedComponents: .date)
                DatePicker("End", selection: $end, in: start...max(start, latestEnd), displayedComponents: .date)
                Text("Pick an end date, up to 30 days later")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            .navigationTitle("Choose dates")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Apply") {
                        let from = calendar.startOfDay(for: start)
                        let through = calendar.startOfDay(for: min(max(end, start), latestEnd))
                        let to = calendar.date(byAdding: .day, value: 1, to: through) ?? through
                        apply(DateInterval(start: from, end: to))
                        dismiss()
                    }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}

/// The period's conversations, newest first, searchable by person or chat id.
private struct InsightsConversationsView: View {
    let model: InsightsScreenModel
    @State private var input = ""
    @State private var search = ""
    @State private var page = 1
    @State private var result: InsightsConversationsPage?
    @State private var error: String?
    @State private var isLoading = false

    private struct Request: Hashable {
        let search: String
        let page: Int
        let filters: InsightsFilters
    }

    var body: some View {
        List {
            if let error {
                Section {
                    HStack {
                        Text(error).font(.footnote)
                        Spacer()
                        Button("Try again") { Task { await load() } }.buttonStyle(.bordered).controlSize(.small)
                    }
                }
            }
            Section {
                if isLoading && result == nil {
                    ProgressView().frame(maxWidth: .infinity)
                } else if let result, result.conversations.isEmpty {
                    Text(search.isEmpty ? "No activity in this period" : "No chats match this search.")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(result?.conversations ?? [], id: \.rowID) { row in
                        InsightsConversationRow(row: row)
                    }
                }
            } header: {
                if let result {
                    Text(result.total == 1 ? "1 conversation started in this period" : "\(InsightsNumbers.exact(Double(result.total))) conversations started in this period")
                }
            } footer: {
                if let result, result.pages > 1 {
                    HStack {
                        Button("Previous", systemImage: "chevron.left") { page = max(1, min(page - 1, result.pages)) }
                            .disabled(page <= 1)
                        Spacer()
                        Text("Page \(result.page) of \(result.pages)")
                        Spacer()
                        Button("Next", systemImage: "chevron.right") { page += 1 }
                            .disabled(page >= result.pages)
                    }
                    .labelStyle(.iconOnly)
                    .padding(.top, 8)
                }
            }
        }
        .opacity(isLoading && result != nil ? 0.5 : 1)
        .searchable(text: $input, prompt: "Search people or chat ids")
        .navigationTitle("Latest conversations")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: input) {
            let next = InsightsScreenModel.searchQuery(input)
            guard next != search else { return }
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            search = next
            page = 1
        }
        .task(id: Request(search: search, page: page, filters: model.filters)) { await load() }
    }

    private func load() async {
        isLoading = true
        defer { isLoading = false }
        do {
            let next = try await model.conversations(search: search, page: page)
            guard !Task.isCancelled else { return }
            result = next
            error = nil
        } catch is CancellationError {
            return
        } catch {
            self.error = "These conversations could not be loaded."
        }
    }
}

private struct InsightsConversationRow: View {
    let row: InsightsConversation

    var body: some View {
        let name = row.name.trimmingCharacters(in: .whitespaces)
        let source = [row.agentName, row.model, row.endpoint].first { !$0.isEmpty }
        VStack(alignment: .leading, spacing: 4) {
            Text(row.firstMessage.isEmpty ? (row.title.isEmpty ? "No message" : row.title) : row.firstMessage)
                .lineLimit(2)
            HStack(spacing: 4) {
                Text(name.isEmpty ? "Unknown user" : name)
                if let source {
                    Text("·")
                    Text(source)
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .lineLimit(1)
            HStack {
                Text(Self.relative(row.date))
                Spacer()
                Text(row.messages > 0 ? "\(InsightsNumbers.exact(Double(row.messages))) messages" : "No messages")
                if row.totalTokens > 0 {
                    Text("\(InsightsNumbers.compact(Double(row.totalTokens))) tokens")
                }
            }
            .font(.caption2)
            .foregroundStyle(.secondary)
            .monospacedDigit()
        }
        .accessibilityElement(children: .combine)
    }

    /// The web's `formatRecentChatDate`: relative within a week, else the date.
    private static func relative(_ value: String) -> String {
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        guard let date = fractional.date(from: value) ?? ISO8601DateFormatter().date(from: value) else { return "-" }
        let now = Date()
        if abs(now.timeIntervalSince(date)) < 7 * 86_400 {
            if abs(now.timeIntervalSince(date)) < 60 { return "now" }
            return date.formatted(.relative(presentation: .numeric, unitsStyle: .narrow))
        }
        let sameYear = Calendar.current.isDate(date, equalTo: now, toGranularity: .year)
        return sameYear
            ? date.formatted(.dateTime.month(.abbreviated).day())
            : date.formatted(.dateTime.month(.abbreviated).day().year())
    }
}

private extension InsightsConversation {
    /// The web keys rows by conversation and person.
    var rowID: String { "\(conversationId):\(userId)" }
}
