import LibreChatProtocol
import SwiftUI

struct EventWatches: View {
    private struct Watch: Decodable, Identifiable, Sendable {
        let id, label, conversationId, expiresAt: String
        let paused: String?
    }
    private struct Page: Decodable, Sendable { let watches: [Watch] }
    private let path = ["agents", "events", "watches"]
    let repository: LibreChatRepository
    let context: EventContext
    let conversation: String
    let onUnauthorized: @MainActor () async -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var watches: [Watch] = []
    @State private var stopping: Watch?
    @State private var failed = false
    @State private var busy = true
    @State private var refresh = UUID()

    var body: some View {
        NavigationStack {
            List {
                if busy { ProgressView("Loading watches") }
                else if failed {
                    Text("Couldn’t verify watches for this chat.")
                    Button("Try again") { refresh = UUID() }
                } else if watches.isEmpty {
                    ContentUnavailableView("No watches in this chat", systemImage: "eye")
                } else {
                    ForEach(watches) { watch in
                        VStack(alignment: .leading, spacing: 6) {
                            Text(watch.label).font(.headline)
                            if let reason = watch.paused {
                                Text("Paused: \(EventRule.label(reason))")
                            }
                            Text("Expires \(automationDate(watch.expiresAt))").foregroundStyle(.secondary)
                            Button("Stop watching", role: .destructive) { stopping = watch }
                                .accessibilityLabel("Stop watching \(watch.label)")
                        }
                    }
                }
            }
            .navigationTitle("Event watches")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Done") { dismiss() } }
            .task(id: refresh) { await update() }
            .alert("Stop watching?", isPresented: Binding(
                get: { stopping != nil }, set: { if !$0 { stopping = nil } }
            ), presenting: stopping) { item in
                Button("Stop watching", role: .destructive) { Task { await update(removing: item) } }
                Button("Cancel", role: .cancel) {}
            } message: { item in Text(item.label) }
        }
    }

    private func update(removing: Watch? = nil) async {
        busy = true
        failed = false
        defer { busy = false }
        do {
            if let removing {
                let request: APIRequest<EmptyResponse> = try ChannelAPI.request(path + [removing.id], method: .delete)
                try await repository.changeEvent(request, context: context)
            }
            let request: APIRequest<Page> = try ChannelAPI.request(path, query: ["conversationId": conversation])
            let page = try await repository.readEvents(request, in: context)
            watches = page.watches.filter { $0.conversationId == conversation }
        } catch {
            if error.isUnauthorized { await onUnauthorized() }
            failed = true
        }
    }
}
