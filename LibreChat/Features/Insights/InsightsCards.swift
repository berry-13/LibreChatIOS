import Charts
import LibreChatDomain
import SwiftUI

/// The web's `format.ts` number styles.
enum InsightsNumbers {
    static func compact(_ value: Double) -> String {
        value.formatted(.number.notation(.compactName).precision(.fractionLength(0...1)))
    }

    static func exact(_ value: Double) -> String {
        value.formatted(.number)
    }

    static func currency(_ value: Double) -> String {
        value.formatted(.currency(code: "USD").precision(.fractionLength(value < 10 ? 2 : 0)))
    }

    static func percent(_ value: Double) -> String {
        value.formatted(.percent.precision(.fractionLength(0)))
    }

    /// The series hues, by slot; slot 0 is the neutral Other.
    static func color(slot: Int) -> Color {
        let palette: [Color] = [.blue, .orange, .green, .purple, .pink, .teal, .yellow, .indigo]
        guard slot > 0 else { return Color.secondary.opacity(0.45) }
        return palette[(slot - 1) % palette.count]
    }
}

struct InsightsCard<Content: View, Action: View>: View {
    let title: String
    let description: String
    @ViewBuilder var action: Action
    @ViewBuilder var content: Content

    init(
        title: String,
        description: String,
        @ViewBuilder action: () -> Action = { EmptyView() },
        @ViewBuilder content: () -> Content
    ) {
        self.title = title
        self.description = description
        self.action = action()
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.headline)
                        .accessibilityAddTraits(.isHeader)
                    Text(description)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                action
            }
            content
        }
        .padding()
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
    }
}

/// A card with nothing to show yet in this period.
struct InsightsQuiet: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, minHeight: 80)
    }
}

/// A horizontal share bar.
struct InsightsBar: View {
    let share: Double
    var tint: Color = .accentColor

    var body: some View {
        Capsule()
            .fill(.quaternary)
            .overlay(alignment: .leading) {
                Capsule()
                    .fill(tint)
                    .scaleEffect(x: max(share > 0 ? 0.02 : 0, min(1, share)), anchor: .leading)
            }
            .frame(height: 6)
            .accessibilityHidden(true)
    }
}

// MARK: - Tiles

/// The headline numbers, each against the same length of time just before.
struct InsightsTiles: View {
    let report: InsightsReport

    private struct Tile: Identifiable {
        let id: String
        let title: String
        let description: String
        let value: (InsightsSummary) -> Double?
        var money = false
    }

    private var tiles: [Tile] {
        let users = Tile(id: "users", title: "Active users", description: "Sent or received at least one message") { Double($0.totalUsers) }
        let conversations = Tile(id: "conversations", title: "Conversations", description: "Started in this period") { Double($0.totalConversations) }
        let messages = Tile(id: "messages", title: "Messages", description: "Sent and received") { Double($0.totalMessages) }
        let tokens = Tile(id: "tokens", title: "Tokens", description: "Counted on messages") { Double($0.totalTokens) }
        let spend = Tile(id: "spend", title: "Spend", description: "At recorded token prices", value: { $0.totalCost }, money: true)
        return [users, conversations, messages, report.summary.totalCost != nil ? spend : tokens]
    }

    var body: some View {
        LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 12) {
            ForEach(tiles) { tile in
                let value = tile.value(report.summary) ?? 0
                let previous = tile.value(report.previous) ?? 0
                let newUsers = tile.id == "users" ? report.summary.newUsers : nil
                VStack(alignment: .leading, spacing: 6) {
                    Text(tile.title)
                        .font(.subheadline.weight(.medium))
                        .lineLimit(1)
                    Text(tile.description)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2, reservesSpace: true)
                    ViewThatFits(in: .horizontal) {
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            valueText(value, money: tile.money)
                            InsightsDelta(current: value, previous: previous, neutral: tile.money)
                        }
                        VStack(alignment: .leading, spacing: 2) {
                            valueText(value, money: tile.money)
                            InsightsDelta(current: value, previous: previous, neutral: tile.money)
                        }
                    }
                    Text(footnote(newUsers: newUsers, previous: previous, money: tile.money))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .topLeading)
                .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
                .accessibilityElement(children: .combine)
            }
        }
    }

    private func valueText(_ value: Double, money: Bool) -> some View {
        Text(money ? InsightsNumbers.currency(value) : InsightsNumbers.compact(value))
            .font(.title2.weight(.semibold))
            .monospacedDigit()
            .accessibilityLabel(money ? InsightsNumbers.currency(value) : InsightsNumbers.exact(value))
    }

    private func footnote(newUsers: Int?, previous: Double, money: Bool) -> String {
        if let newUsers {
            return newUsers == 1 ? "1 new account this period" : "\(InsightsNumbers.exact(Double(newUsers))) new accounts this period"
        }
        let value = money ? InsightsNumbers.currency(previous) : InsightsNumbers.compact(previous)
        return "\(value) in the previous period"
    }
}

/// The change against the previous period. Spend going up is not good news,
/// so its change stays uncoloured.
struct InsightsDelta: View {
    let current: Double
    let previous: Double
    let neutral: Bool

    var body: some View {
        if let delta = InsightsFormat.change(current: current, previous: previous) {
            let rounded = Int((delta * 100).rounded())
            let value = InsightsNumbers.percent(abs(delta))
            HStack(spacing: 1) {
                if rounded != 0 {
                    Image(systemName: rounded > 0 ? "arrow.up.right" : "arrow.down.right")
                        .font(.caption2.weight(.bold))
                }
                Text(rounded == 0 ? "0%" : value)
            }
            .font(.caption.weight(.medium))
            .monospacedDigit()
            .foregroundStyle(neutral || rounded == 0 ? Color.secondary : rounded > 0 ? Color.green : Color.red)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(
                rounded == 0
                    ? "No change from the previous period"
                    : rounded > 0 ? "Up \(value) from the previous period" : "Down \(value) from the previous period"
            )
        } else if current > 0 {
            Text("New this period")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}

// MARK: - Activity

/// The period over time against the one before it, one measure at a time so
/// two scales never share an axis.
struct InsightsActivity: View {
    let report: InsightsReport

    enum Metric: String, CaseIterable, Identifiable {
        case messages, conversations, users, totalTokens
        var id: Self { self }

        var label: String {
            switch self {
            case .messages: "Messages"
            case .conversations: "Conversations"
            case .users: "People"
            case .totalTokens: "Tokens"
            }
        }

        var description: String {
            switch self {
            case .messages: "Messages sent and received, this period against the one before"
            case .conversations: "Conversations started, this period against the one before"
            case .users: "People active each day, this period against the one before"
            case .totalTokens: "Tokens on messages, this period against the one before"
            }
        }

        func value(_ point: InsightsPoint) -> Double {
            switch self {
            case .messages: Double(point.messages)
            case .conversations: Double(point.conversations)
            case .users: Double(point.users)
            case .totalTokens: Double(point.totalTokens)
            }
        }
    }

    private struct Bar: Identifiable {
        let id: String
        let category: String
        let series: String
        let value: Double
    }

    @State private var metric: Metric = .messages
    private let current = "This period"
    private let previous = "Previous period"

    var body: some View {
        let hourly = report.range.bucket == "hour"
        let labels = report.timeline.map { label(for: $0.date, template: hourly ? "EEEjmm" : "EEEMMMd") }
        let ticks = Dictionary(
            zip(labels, report.timeline.map { label(for: $0.date, template: hourly ? "j" : "MMMd") }),
            uniquingKeysWith: { first, _ in first }
        )
        let bars = report.timeline.indices.flatMap { index -> [Bar] in
            let earlier = index < report.previousTimeline.count ? metric.value(report.previousTimeline[index]) : 0
            return [
                Bar(id: "p\(index)", category: labels[index], series: previous, value: earlier),
                Bar(id: "c\(index)", category: labels[index], series: current, value: metric.value(report.timeline[index]))
            ]
        }
        let stride = max(1, labels.count / 4)
        let tickValues = labels.enumerated().filter { $0.offset % stride == 0 }.map(\.element)
        InsightsCard(title: "Activity", description: metric.description) {
            Picker("Measure", selection: $metric) {
                ForEach(Metric.allCases) { Text($0.label).tag($0) }
            }
            .pickerStyle(.menu)
            .labelsHidden()
        } content: {
            if bars.allSatisfy({ $0.value == 0 }) {
                InsightsQuiet(text: "No activity in this period")
            } else {
                Chart(bars) { bar in
                    BarMark(
                        x: .value("Date", bar.category),
                        y: .value(metric.label, bar.value)
                    )
                    .position(by: .value("Period", bar.series))
                    .foregroundStyle(by: .value("Period", bar.series))
                }
                .chartForegroundStyleScale([previous: Color.secondary.opacity(0.4), current: Color.accentColor])
                .chartXAxis {
                    AxisMarks(values: tickValues) { value in
                        AxisValueLabel {
                            if let category = value.as(String.self) { Text(ticks[category] ?? category) }
                        }
                    }
                }
                .chartYAxis {
                    AxisMarks { value in
                        AxisGridLine()
                        AxisValueLabel {
                            if let number = value.as(Double.self) { Text(InsightsNumbers.compact(number)) }
                        }
                    }
                }
                .chartLegend(position: .bottom, alignment: .leading)
                .frame(height: 200)
                .accessibilityLabel("\(metric.label), this period against the one before")
            }
        }
    }

    /// A bucket key in a reader's words, or the key itself when it names no real date.
    private func label(for key: String, template: String) -> String {
        guard let date = InsightsFormat.bucketDate(key) else { return key }
        let formatter = DateFormatter()
        formatter.setLocalizedDateFormatFromTemplate(template)
        return formatter.string(from: date)
    }
}

// MARK: - Usage

/// Where the period's spend went, by the model that ran; responses when no
/// spend is recorded. Other holds everything the named models do not.
struct InsightsModels: View {
    let report: InsightsReport

    private struct Slice: Identifiable {
        let id: String
        let label: String
        let value: Double
        let slot: Int
    }

    var body: some View {
        let priced = report.models.contains { $0.cost != nil }
        let measure: (InsightsModel) -> Double = { priced ? ($0.cost ?? 0) : Double($0.messages) }
        let shown = Array(report.models.prefix(4))
        let listed = report.models.reduce(0) { $0 + measure($1) }
        let whole = priced ? report.summary.totalCost : Double(report.quality.responses)
        let total = max(listed, whole ?? listed)
        let rest = total - shown.reduce(0) { $0 + measure($1) }
        let display: (Double) -> String = { priced ? InsightsNumbers.currency($0) : InsightsNumbers.exact($0) }
        var slices = shown.enumerated().map { index, row in
            Slice(id: row.model.isEmpty ? "unknown" : row.model, label: row.model.isEmpty ? "Unknown" : row.model, value: measure(row), slot: index + 1)
        }
        if rest > 0 { slices.append(Slice(id: "other", label: "Other", value: rest, slot: 0)) }
        return InsightsCard(
            title: priced ? "Spend by model" : "Responses by model",
            description: priced ? "Share of this period's spend" : "Share of this period's responses, by the model that wrote them"
        ) {
            if total == 0 {
                InsightsQuiet(text: "No activity in this period")
            } else {
                Chart(slices) { slice in
                    SectorMark(angle: .value("Share", slice.value), innerRadius: .ratio(0.62), angularInset: 1)
                        .foregroundStyle(InsightsNumbers.color(slot: slice.slot))
                }
                .chartBackground { _ in
                    VStack(spacing: 0) {
                        Text(display(total)).font(.headline).monospacedDigit()
                        Text("Total").font(.caption).foregroundStyle(.secondary)
                    }
                }
                .frame(height: 180)
                .accessibilityHidden(true)
                VStack(spacing: 8) {
                    ForEach(slices) { slice in
                        HStack(spacing: 8) {
                            Circle().fill(InsightsNumbers.color(slot: slice.slot)).frame(width: 8, height: 8)
                            Text(slice.label).lineLimit(1)
                            Spacer()
                            Text(display(slice.value)).monospacedDigit()
                            Text(InsightsNumbers.percent(slice.value / total))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                                .frame(minWidth: 36, alignment: .trailing)
                        }
                        .font(.subheadline)
                        .accessibilityElement(children: .combine)
                    }
                }
            }
        }
    }
}

/// The agents people started the most conversations with.
struct InsightsAgents: View {
    let report: InsightsReport

    var body: some View {
        let rows = Array(report.topAgents.prefix(6))
        let top = Double(rows.map(\.conversations).max() ?? 0)
        InsightsCard(title: "Top agents", description: "Conversations started, and the people who started them") {
            if rows.isEmpty {
                InsightsQuiet(text: "No agent conversations in this period")
            } else {
                VStack(spacing: 12) {
                    ForEach(rows) { row in
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text(row.name).font(.subheadline.weight(.medium)).lineLimit(1)
                                Spacer()
                                Text(InsightsNumbers.exact(Double(row.conversations))).monospacedDigit()
                            }
                            InsightsBar(share: top > 0 ? Double(row.conversations) / top : 0)
                            Text(row.users == 1 ? "1 person" : "\(InsightsNumbers.exact(Double(row.users))) people")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
            }
        }
    }
}

/// How the deployment's conversations split across endpoints.
struct InsightsEndpoints: View {
    let report: InsightsReport

    private static let slots: [String: Int] = [
        "agents": 1, "openAI": 2, "anthropic": 3, "google": 4, "azureOpenAI": 5, "bedrock": 6, "assistants": 7
    ]

    private struct Segment: Identifiable {
        let id: String
        let label: String
        let value: Int
        let slot: Int
    }

    var body: some View {
        let total = max(report.summary.totalConversations, report.endpoints.reduce(0) { $0 + $1.conversations })
        let named = Array(report.endpoints.prefix(5))
        let other = total - named.reduce(0) { $0 + $1.conversations }
        // A custom endpoint takes the first hue no known endpoint on screen holds.
        let taken = Set(named.compactMap { Self.slots[$0.endpoint] })
        var free = (1...7).filter { !taken.contains($0) }
        var segments = named.map { row in
            Segment(
                id: row.endpoint.isEmpty ? "unknown" : row.endpoint,
                label: row.endpoint.isEmpty ? "Unknown" : row.endpoint,
                value: row.conversations,
                slot: Self.slots[row.endpoint] ?? (free.isEmpty ? 8 : free.removeFirst())
            )
        }
        if other > 0 { segments.append(Segment(id: "other", label: "Other", value: other, slot: 0)) }
        return InsightsCard(title: "Endpoints", description: "Conversations started, by the endpoint they used") {
            if total == 0 {
                InsightsQuiet(text: "No activity in this period")
            } else {
                GeometryReader { proxy in
                    HStack(spacing: 2) {
                        ForEach(segments) { segment in
                            InsightsNumbers.color(slot: segment.slot)
                                .frame(width: max(2, proxy.size.width * Double(segment.value) / Double(total) - 2))
                        }
                    }
                    .clipShape(Capsule())
                }
                .frame(height: 8)
                .accessibilityHidden(true)
                VStack(spacing: 8) {
                    ForEach(segments) { segment in
                        HStack(spacing: 8) {
                            Circle().fill(InsightsNumbers.color(slot: segment.slot)).frame(width: 8, height: 8)
                            Text(segment.label).lineLimit(1)
                            Spacer()
                            Text(InsightsNumbers.exact(Double(segment.value))).monospacedDigit()
                            Text(InsightsNumbers.percent(Double(segment.value) / Double(total)))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                                .frame(minWidth: 36, alignment: .trailing)
                        }
                        .font(.subheadline)
                        .accessibilityElement(children: .combine)
                    }
                }
            }
        }
    }
}

// MARK: - Rhythm and quality

/// When in the week people send messages, in the viewer's time zone.
struct InsightsRhythm: View {
    let report: InsightsReport

    var body: some View {
        let peak = report.heatmap.flatMap { $0 }.max() ?? 0
        let weekdays = Calendar.current.shortWeekdaySymbols
        let fullWeekdays = Calendar.current.weekdaySymbols
        InsightsCard(title: "When people chat", description: "Messages sent by weekday and hour, in your time zone") {
            if peak == 0 {
                InsightsQuiet(text: "No activity in this period")
            } else {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(Array(report.heatmap.prefix(7).enumerated()), id: \.offset) { day, hours in
                        HStack(spacing: 2) {
                            Text(weekdays[day % 7])
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .frame(width: 30, alignment: .leading)
                            ForEach(Array(hours.prefix(24).enumerated()), id: \.offset) { _, count in
                                RoundedRectangle(cornerRadius: 2)
                                    .fill(Color.accentColor.opacity(count == 0 ? 0.08 : 0.2 + 0.8 * Double(count) / Double(peak)))
                                    .aspectRatio(1, contentMode: .fit)
                            }
                        }
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(fullWeekdays[day % 7])
                        .accessibilityValue(summary(hours))
                    }
                    HStack {
                        Text("00").padding(.leading, 32)
                        Spacer()
                        Text("12")
                        Spacer()
                        Text("23")
                    }
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                }
            }
        }
    }

    private func summary(_ hours: [Int]) -> String {
        let total = hours.reduce(0, +)
        guard total > 0, let busiest = hours.indices.max(by: { hours[$0] < hours[$1] }) else { return "No messages" }
        let formatter = DateFormatter()
        formatter.setLocalizedDateFormatFromTemplate("j")
        let hour = Calendar.current.date(bySettingHour: busiest, minute: 0, second: 0, of: Date()).map(formatter.string(from:)) ?? "\(busiest)"
        return "\(InsightsNumbers.exact(Double(total))) messages, busiest at \(hour)"
    }
}

/// How the responses landed: the feedback people left and the ones that failed.
struct InsightsQualityCard: View {
    let report: InsightsReport

    var body: some View {
        let quality = report.quality
        let rated = quality.positive + quality.negative
        InsightsCard(title: "Response quality", description: "Feedback on responses, failures, and conversation length") {
            VStack(spacing: 16) {
                row(
                    "Positive feedback",
                    share: rated > 0 ? Double(quality.positive) / Double(rated) : nil,
                    note: "\(quality.positive) positive, \(quality.negative) negative",
                    tint: .green
                )
                row(
                    "Failed responses",
                    share: quality.responses > 0 ? Double(quality.errors) / Double(quality.responses) : nil,
                    note: "\(quality.errors) of \(quality.responses) responses failed",
                    tint: .red
                )
            }
        }
    }

    private func row(_ label: String, share: Double?, note: String, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(label).font(.subheadline.weight(.medium))
                Spacer()
                Text(share.map(InsightsNumbers.percent) ?? "-").font(.subheadline.weight(.semibold)).monospacedDigit()
            }
            InsightsBar(share: share ?? 0, tint: tint)
            Text(note).font(.caption).foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }
}

// MARK: - People

/// Who used it most, and who has gone quiet.
struct InsightsPeople: View {
    let report: InsightsReport
    @State private var showsQuiet = false

    private struct Row: Identifiable {
        let id: String
        let name: String
        let email: String
        let messages: Int
        let detail: String
        let share: Double?
    }

    var body: some View {
        let total = Double(max(1, report.summary.totalMessages))
        let rows: [Row] = showsQuiet
            ? report.churnedUsers.prefix(8).map { user in
                Row(id: user.userId, name: user.name, email: user.email, messages: user.messages,
                    detail: "Last seen \(lastSeen(user.lastSeen))", share: nil)
            }
            : report.topUsers.prefix(8).map { user in
                Row(id: user.userId, name: user.name, email: user.email, messages: user.messages,
                    detail: InsightsNumbers.percent(Double(user.messages) / total), share: Double(user.messages) / total)
            }
        InsightsCard(
            title: "People",
            description: showsQuiet
                ? "People whose latest message turned 28 days old in this period"
                : "Who sent the most messages in this period"
        ) {
            Picker("People", selection: $showsQuiet) {
                Text("Top users").tag(false)
                Text("Gone quiet").tag(true)
            }
            .pickerStyle(.menu)
            .labelsHidden()
        } content: {
            if rows.isEmpty {
                InsightsQuiet(text: showsQuiet ? "Nobody has gone quiet in this period" : "No activity in this period")
            } else {
                VStack(spacing: 12) {
                    ForEach(rows) { row in
                        HStack(spacing: 12) {
                            VStack(alignment: .leading, spacing: 2) {
                                let name = row.name.trimmingCharacters(in: .whitespaces)
                                Text(name.isEmpty ? "Unknown user" : name).font(.subheadline.weight(.medium)).lineLimit(1)
                                if !row.email.isEmpty {
                                    Text(row.email).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                }
                                if let share = row.share {
                                    InsightsBar(share: share).frame(maxWidth: 140)
                                }
                            }
                            Spacer()
                            VStack(alignment: .trailing, spacing: 2) {
                                Text(InsightsNumbers.exact(Double(row.messages))).monospacedDigit()
                                Text(row.detail).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
            }
        }
    }

    private func lastSeen(_ value: String) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let date = formatter.date(from: value) ?? ISO8601DateFormatter().date(from: value) ?? InsightsFormat.bucketDate(value)
        return date?.formatted(.dateTime.month(.abbreviated).day()) ?? "-"
    }
}
