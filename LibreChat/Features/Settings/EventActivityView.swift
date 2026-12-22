import LibreChatDomain
import LibreChatProtocol
import SwiftUI

struct EventActivityView: View {
    let repository: LibreChatRepository
    let context: EventContext
    let onUnauthorized: @MainActor () async -> Void
    let openConversation: ((LibreChatDomain.Conversation) -> Void)?

    @State private(set) var ruleLimit = 20
    @State private(set) var actors: [String]?
    @State private var access: AgentSubscriptions.Item?
    @State private var editor: SubscriptionSelection?
    @State private var subscriptions = false
    @State private var items: [AgentSubscriptions.Item] = []
    @State private var activity: [AgentEventActivity] = []
    @State private var next: String?
    @State private var loading = true
    @State private var failed = false
    @State private var retryCursor: String?
    @State private var generation = UUID()
    @State private var opening: String?
    @State private var chatFailed = false

    var body: some View {
        List {
            Picker("Show", selection: $subscriptions) {
                Text("Activity").tag(false)
                Text("Subscriptions").tag(true)
            }
            .pickerStyle(.segmented)
            if subscriptions {
                if context.create {
                    Button("Add subscription", systemImage: "plus") { editor = SubscriptionSelection(item: nil) }
                }
                ForEach(items) { item in
                    VStack(alignment: .leading, spacing: 6) {
                        Text(item.events.map(EventRule.label).joined(separator: ", ")).font(.headline)
                        Text(item.agentId).foregroundStyle(.secondary)
                        Text(item.prompt).lineLimit(4).textSelection(.enabled)
                        if let reason = item.suspended?.reason {
                            Label(reason.replacingOccurrences(of: "_", with: " "), systemImage: "pause.circle")
                        } else {
                            Text(item.enabled ? "Enabled" : "Disabled").font(.footnote)
                        }
                        Button("Manage", systemImage: "slider.horizontal.3") { editor = SubscriptionSelection(item: item) }
                            .buttonStyle(.borderless)
                            .frame(minHeight: 44)
                            .accessibilityLabel("Manage subscription for \(item.agentId)")
                        Button("Background access", systemImage: "key") { access = item }
                            .buttonStyle(.borderless)
                            .frame(minHeight: 44)
                            .accessibilityHint("For \(item.agentId)")
                    }
                }
            } else {
                ForEach(activity) { event in
                    VStack(alignment: .leading, spacing: 6) {
                        Text(event.label ?? EventRule.label(event.type)).font(.headline)
                        if event.label != nil { Text(EventRule.label(event.type)) }
                        if let actor = event.actor { Text(actor) }
                        Text(automationDate(event.receivedAt)).foregroundStyle(.secondary)
                        Text((event.run?.status ?? event.outcome).replacingOccurrences(of: "_", with: " ").capitalized)
                        if let reason = event.run?.reason ?? event.reason {
                            Text(reason.replacingOccurrences(of: "_", with: " ")).font(.footnote)
                        }
                        if let chat = event.run?.conversationId, !chat.isEmpty, openConversation != nil {
                            Button("Open chat", systemImage: "bubble.left") { opening = chat }
                                .buttonStyle(.borderless)
                                .disabled(opening != nil)
                        }
                    }
                }
            }
            if loading {
                ProgressView("Loading…")
            } else if failed {
                Button("Couldn’t load events. Try again") { Task { await load(before: retryCursor) } }
            } else if subscriptions ? items.isEmpty : activity.isEmpty && next == nil {
                ContentUnavailableView(subscriptions ? "No subscriptions" : "No events yet", systemImage: "bolt.horizontal.circle")
            } else if let next, !subscriptions {
                Button("Load earlier events") { Task { await load(before: next) } }
            }
        }
        .navigationTitle("Agent events")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: $access, onDismiss: { Task { await load(before: nil) } }) { item in
            NavigationStack {
                ScheduleAccess(events: self, subscription: item.id)
            }
        }
        .sheet(item: $editor, onDismiss: { Task { await load(before: nil) } }) { selection in
            SubscriptionEditor(parent: self, item: selection.item)
        }
        .refreshable { await load(before: nil) }
        .task(id: subscriptions) {
            opening = nil
            items = []
            activity = []
            next = nil
            await load(before: nil)
        }
        .task(id: opening) {
            guard let opening else { return }
            defer { if self.opening == opening { self.opening = nil } }
            do {
                let chat = try await repository.eventChat(opening, in: context)
                if !Task.isCancelled { openConversation?(chat) }
            } catch {
                if Task.isCancelled { return }
                if error.isUnauthorized { await onUnauthorized() }
                else { chatFailed = true }
            }
        }
        .alert("Couldn’t open this chat.", isPresented: $chatFailed) { Button("OK") {} }
    }

    private func load(before: String?) async {
        let id = UUID()
        generation = id
        loading = true
        failed = false
        defer { if id == generation { loading = false } }
        do {
            if subscriptions {
                let result = try await repository.readEvents(AgentEventsAPI.subscriptions(), in: context)
                guard generation == id else { return }
                ruleLimit = min(50, result.rules ?? 20)
                actors = result.actors
                items = result.subscriptions
            } else {
                let result = try await repository.readEvents(AgentEventsAPI.activity(before: before), in: context)
                guard generation == id else { return }
                if before == nil { activity = [] }
                var seen = Set(activity.map(\.id))
                activity += result.activity.filter { seen.insert($0.id).inserted }
                next = result.next == before || result.next?.isEmpty == true ? nil : result.next
            }
        } catch {
            guard generation == id, !Task.isCancelled else { return }
            if before == nil { items = []; activity = []; next = nil }
            retryCursor = before
            failed = true
            if error.isUnauthorized { await onUnauthorized() }
        }
    }
}
